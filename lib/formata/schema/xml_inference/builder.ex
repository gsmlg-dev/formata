defmodule Formata.Schema.XMLInference.Builder do
  @moduledoc false

  alias Formata.{Error, Schema.XMLInference}
  alias Formata.Schema.XMLInference.{Particles, Scalar}
  alias Formata.Schema.XMLSchema.Node
  alias Formata.XML.{Attribute, CDATA, Document, Element, Name}

  @xs "http://www.w3.org/2001/XMLSchema"
  @xsi "http://www.w3.org/2001/XMLSchema-instance"
  @xml "http://www.w3.org/XML/1998/namespace"

  def build([root | _] = roots, config) do
    target = root.name.uri
    name = root.name.local

    roots
    |> Enum.with_index()
    |> Enum.each(fn {element, index} ->
      if element.name.local != name or element.name.uri != target do
        fail(:schema, :root_mismatch, "samples must have the same expanded root name", index, [])
      end

      check(element, target, index, [])
    end)

    state = %{
      types: config.types,
      max_fields: config.max_fields,
      fields: 0,
      prefix: if(target, do: "tns:", else: ""),
      definitions: [],
      next: 1
    }

    {declaration, state} = declare(name, roots, [], state)

    {namespace, bindings} =
      if target do
        {[{"targetNamespace", target}], %{"xs" => @xs, "tns" => target}}
      else
        {[], %{"xs" => @xs}}
      end

    schema = xs("schema", namespace, [declaration | Enum.reverse(state.definitions)])
    {:ok, %Document{root: %{schema | namespaces: bindings}}}
  catch
    {__MODULE__, error} -> {:error, [error]}
  end

  # Validate names before merging. Keep instance indexes for diagnostics and
  # compare the actual URI, irrespective of a sample's choice of prefixes.
  defp check(element, target, sample, path) do
    check_uri(element.name.uri, target, sample, path)

    element.attributes
    |> Enum.with_index()
    |> Enum.each(fn {attr, index} ->
      case attr.name do
        %Name{uri: @xml} ->
          :ok

        %Name{uri: @xsi, local: key}
        when key in ["nil", "schemaLocation", "noNamespaceSchemaLocation"] ->
          :ok

        %Name{uri: @xsi} ->
          fail(
            :unsupported,
            :unsupported_xsi_attribute,
            "cannot infer a declared type from this xsi attribute",
            sample,
            [index, :attributes | path]
          )

        %Name{local: "xmlns"} ->
          fail(
            :unsupported,
            :unsupported_attribute,
            "XSD reserves the local attribute name xmlns",
            sample,
            [index, :attributes | path]
          )

        %Name{uri: uri} ->
          check_uri(uri, target, sample, [index, :attributes | path])
      end
    end)

    element.children
    |> Enum.with_index()
    |> Enum.each(fn
      {%Element{} = child, index} -> check(child, target, sample, [index, :children | path])
      _ -> :ok
    end)
  end

  defp check_uri(nil, _, _, _), do: :ok
  defp check_uri(target, target, _, _) when target not in [@xs, @xsi, @xml], do: :ok

  defp check_uri(_, _, sample, path) do
    fail(
      :unsupported,
      :unsupported_namespace,
      "one inferred XSD can only declare names in the root namespace or no namespace",
      sample,
      path
    )
  end

  defp fail(kind, code, message, sample, path) do
    error =
      Error.new(kind, code, message,
        backend: XMLInference,
        format: :xml,
        path: Enum.reverse(path),
        details: %{sample: sample}
      )

    throw({__MODULE__, error})
  end

  defp check_fields(state, count) do
    actual = state.fields + count

    if actual > state.max_fields do
      error =
        Error.new(:schema, :limit_exceeded, "XML inference max_fields exceeded",
          backend: XMLInference,
          format: :xml,
          details: %{limit: :max_fields, max: state.max_fields, actual: actual}
        )

      throw({__MODULE__, error})
    end

    actual
  end

  defp charge(state, count), do: %{state | fields: check_fields(state, count)}

  defp declare(name, elements, options, state) do
    {attributes, state} = attributes(elements, charge(state, 1))
    {nillable, contents} = content_sources(elements)
    {type, state} = content_type(contents, attributes, state)
    {xs("element", [{"name", name}, {"type", type}] ++ nillable ++ options), state}
  end

  # Nilled instances still contribute attributes, but say nothing about
  # required children or scalar type. Instance validation checks nil syntax.
  defp content_sources(elements) do
    Enum.reduce(elements, {[], []}, fn element, {nillable, sources} ->
      case Enum.find(element.attributes, &match?(%Name{uri: @xsi, local: "nil"}, &1.name)) do
        nil ->
          {nillable, [element | sources]}

        attr ->
          rest =
            if Node.trim(attr.value) in ["true", "1"], do: sources, else: [element | sources]

          {[{"nillable", "true"}], rest}
      end
    end)
  end

  defp content_type(elements, attributes, state) do
    case Particles.infer(elements) do
      nil ->
        type = Scalar.type(Stream.map(elements, &text/1), state.types)

        if attributes == [] do
          {type, state}
        else
          extension = xs("extension", [{"base", type}], attributes)
          complex([], [xs("simpleContent", [], [extension])], state)
        end

      {kind, options, fields} ->
        check_fields(state, length(fields))

        {children, state} =
          Enum.map_reduce(fields, state, fn {{name, qualified}, group, occurs}, acc ->
            declare(name, group, form(qualified) ++ occurs, acc)
          end)

        mixed =
          if Enum.any?(elements, &(Node.trim(text(&1)) != "")), do: [{"mixed", "true"}], else: []

        complex(mixed, [xs(kind, options, children) | attributes], state)
    end
  end

  # Named definitions keep the schema tree shallow even for deeply nested
  # samples. Number in deterministic traversal order and avoid copying paths.
  defp complex(options, children, state) do
    name = "Type" <> Integer.to_string(state.next)
    definition = xs("complexType", [{"name", name} | options], children)

    {state.prefix <> name,
     %{state | definitions: [definition | state.definitions], next: state.next + 1}}
  end

  defp attributes(elements, state) do
    total = length(elements)

    groups =
      Enum.reduce(elements, %{}, fn element, groups ->
        groups = Enum.reduce(element.attributes, groups, &add_attribute/2)
        check_fields(state, map_size(groups))
        groups
      end)

    state = charge(state, map_size(groups))
    {xml, groups} = Map.pop(groups, :xml)

    fields =
      groups
      |> Enum.sort_by(&elem(&1, 0))
      |> Enum.map(fn {{name, qualified}, values} ->
        use = if length(values) == total, do: "required", else: "optional"

        xs(
          "attribute",
          [{"name", name}, {"type", Scalar.type(values, state.types)}, {"use", use}] ++
            form(qualified)
        )
      end)

    if xml do
      wildcard = xs("anyAttribute", [{"namespace", @xml}, {"processContents", "skip"}])
      {fields ++ [wildcard], state}
    else
      {fields, state}
    end
  end

  defp add_attribute(%Attribute{name: %Name{uri: @xsi}}, groups), do: groups
  defp add_attribute(%Attribute{name: %Name{uri: @xml}}, groups), do: Map.put(groups, :xml, true)

  defp add_attribute(attr, groups) do
    Map.update(groups, Particles.key(attr), [attr.value], &[attr.value | &1])
  end

  defp text(element) do
    element.children
    |> Enum.map(fn
      %CDATA{value: value} -> value
      value when is_binary(value) -> value
      _ -> []
    end)
    |> IO.iodata_to_binary()
  end

  defp form(true), do: [{"form", "qualified"}]
  defp form(false), do: []

  defp xs(local, attributes, children \\ []) do
    %Element{
      name: %Name{local: local, prefix: "xs", uri: @xs},
      attributes:
        Enum.map(attributes, fn {name, value} ->
          %Attribute{name: %Name{local: name}, value: value}
        end),
      children: children
    }
  end
end
