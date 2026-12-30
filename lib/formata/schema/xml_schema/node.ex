defmodule Formata.Schema.XMLSchema.Node do
  @moduledoc false

  alias Formata.Error
  alias Formata.Schema.XMLSchema
  alias Formata.Schema.XMLSchema.{Names, Simple}
  alias Formata.XML.{CDATA, Element, Name, Namespaces}

  @xsd "http://www.w3.org/2001/XMLSchema"
  @xml "http://www.w3.org/XML/1998/namespace"

  # XML nodes store only local namespace declarations. Resolve QName-valued
  # schema attributes in their lexical scope, including the default binding.
  def read(element, inherited \\ Namespaces.initial(), path \\ []) do
    %Element{name: name, namespaces: ns, attributes: attrs} = element
    node = %{tag: name.local, scope: scope(inherited, ns), path: path, raw: element}

    if name.uri != @xsd, do: fail(node, :invalid_schema, "expected an XML Schema component")

    values =
      Enum.reduce(attrs, %{}, fn
        %{name: %{uri: nil, local: key}, value: value}, acc ->
          Map.put(
            acc,
            key,
            if(key in ["value", "fixed", "default"], do: value, else: trim(value))
          )

        %{name: %{uri: @xml, local: "lang"}}, acc when name.local == "schema" ->
          acc

        %{name: %{uri: @xsd}}, _ ->
          fail(node, :invalid_schema, "unexpected qualified schema attribute")

        _, acc ->
          acc
      end)

    Map.put(node, :attrs, values)
  end

  def scope(parent, ns) do
    scope = Map.merge(parent, ns)
    if scope[nil] == "", do: Map.delete(scope, nil), else: scope
  end

  def children(node) do
    items =
      node.raw.children
      |> Enum.with_index()
      |> Enum.flat_map(fn
        {%Element{} = child, i} ->
          [
            Map.put(
              read(child, node.scope, node.path ++ [:children, i]),
              :context,
              Map.get(node, :context)
            )
          ]

        {%CDATA{value: value}, _} ->
          whitespace!(node, value)

        {text, _} when is_binary(text) ->
          whitespace!(node, text)

        _ ->
          []
      end)

    case items do
      [%{tag: "annotation"} = ann | rest] when node.tag != "schema" ->
        annotation(ann)
        rest

      items ->
        items
    end
  end

  def annotation(node) do
    allow(node, [])

    Enum.each(node.raw.children, fn
      %Element{name: %Name{uri: @xsd, local: tag}} = item
      when tag in ["appinfo", "documentation"] ->
        Enum.each(item.attributes, fn
          %{name: %Name{uri: @xml, local: "lang"}, value: lang} when tag == "documentation" ->
            annotation_value(node, "xml:lang", "language", lang)

          %{name: %Name{uri: nil, local: "source"}, value: source} ->
            annotation_value(node, "source", "anyURI", source)

          %{name: %Name{uri: ns}} when ns in [nil, @xsd] ->
            fail(node, :invalid_schema, "invalid attribute on #{tag}")

          _ ->
            :ok
        end)

      %Element{} ->
        fail(node, :invalid_schema, "unexpected component in annotation")

      %CDATA{value: text} ->
        whitespace!(node, text)

      text when is_binary(text) ->
        whitespace!(node, text)

      _ ->
        :ok
    end)
  end

  defp annotation_value(node, attribute, type, value) do
    {:ok, simple} = Simple.builtin(type)

    case Simple.parse(simple, value) do
      {:ok, _} -> :ok
      {:error, :limit_exceeded, message} -> fail(node, :limit_exceeded, message)
      _ -> fail(node, :invalid_schema, "invalid #{attribute} in annotation")
    end
  end

  defp whitespace!(node, text) do
    if trim(text) != "",
      do: fail(node, :invalid_schema, "unexpected character data in #{node.tag}")

    []
  end

  def trim(text) do
    rest = leading(text)
    binary_part(rest, 0, trailing(rest, byte_size(rest)))
  end

  defp leading(<<c, rest::binary>>) when c in [9, 10, 13, 32], do: leading(rest)
  defp leading(text), do: text
  defp trailing(_, 0), do: 0

  defp trailing(text, n) do
    if :binary.at(text, n - 1) in [9, 10, 13, 32], do: trailing(text, n - 1), else: n
  end

  def empty(node) do
    case children(node) do
      [] -> :ok
      [child | _] -> unsupported(child)
    end
  end

  # Keep unsupported vocabulary distinct from illegal uses of implemented
  # components. In particular a second annotation is a schema error.
  @components ~w(schema annotation simpleType complexType element attribute
    attributeGroup group choice all sequence any anyAttribute key keyref unique
    field selector include import notation redefine extension restriction simpleContent complexContent
    list union length minLength maxLength pattern enumeration whiteSpace maxInclusive
    maxExclusive minInclusive minExclusive totalDigits fractionDigits)
  @unsupported_attributes ~w(xpathDefaultNamespace defaultAttributes
    defaultAttributesApply inheritable notNamespace notQName mode)

  def allow(node, keys) do
    Enum.each(node.attrs, fn
      {"id", value} ->
        ncname(node, value)

      {key, _} ->
        unless key in keys do
          code =
            if key in @unsupported_attributes or
                 (key == "targetNamespace" and node.tag in ["element", "attribute"]),
               do: :unsupported_attribute,
               else: :invalid_schema

          fail(node, code, "unexpected attribute #{key} on #{node.tag}", %{
            attribute: key
          })
        end
    end)
  end

  def get!(node, name) do
    Map.get_lazy(node.attrs, name, fn ->
      fail(node, :missing_attribute, "missing #{name} on #{node.tag}", %{attribute: name})
    end)
  end

  def name(node), do: ncname(node, get!(node, "name"))

  defp ncname(node, value) do
    unless Names.valid_ncname?(value), do: fail(node, :invalid_name, "expected an XML NCName")
    value
  end

  def option(node, key, allowed, fallback) do
    value = Map.get(node.attrs, key, fallback)
    if value not in allowed, do: fail(node, :invalid_schema, "invalid #{key} on #{node.tag}")
    value
  end

  def boolean(node, key, fallback \\ false) do
    case node.attrs[key] do
      nil -> fallback
      v when v in ["true", "1"] -> true
      v when v in ["false", "0"] -> false
      _ -> fail(node, :invalid_schema, "invalid boolean for #{key}")
    end
  end

  def methods(node, key, allowed, default) do
    case node.attrs[key] do
      nil ->
        Enum.filter(default, &(&1 in allowed))

      "#all" ->
        allowed

      value ->
        methods = String.split(value, ~r/[\x20\t\r\n]+/, trim: true, parts: 257)
        if length(methods) > 256, do: fail(node, :limit_exceeded, "too many derivation methods")

        unless Enum.all?(methods, &(&1 in allowed)),
          do: fail(node, :invalid_schema, "invalid #{key} on #{node.tag}")

        Enum.uniq(methods)
    end
  end

  def qname(node, text) do
    case expand(text, node.scope) do
      {:ok, {namespace, local}} ->
        ctx = node.context
        ns = namespace || ctx.adopt

        unless ns == ctx.target or ns == @xsd or MapSet.member?(ctx.imports, ns) do
          fail(node, :namespace_not_imported, "reference to a namespace without xs:import", %{
            namespace: ns
          })
        end

        {ns, local}

      :error ->
        fail(node, :invalid_qname, "invalid or unbound QName #{inspect(text)}")
    end
  end

  def expand(text, scope) do
    case :binary.split(text, ":") do
      [local] ->
        if Names.valid_ncname?(local), do: {:ok, {scope[nil], local}}, else: :error

      [prefix, local] ->
        if Names.valid_ncname?(prefix) and Names.valid_ncname?(local) and
             Map.has_key?(scope, prefix), do: {:ok, {scope[prefix], local}}, else: :error
    end
  end

  def unsupported(%{tag: tag} = node) when tag in @components,
    do: fail(node, :invalid_schema, "misplaced XSD component #{tag}")

  def unsupported(%{tag: tag} = node)
      when tag in ~w(assert assertion alternative openContent defaultOpenContent override explicitTimezone minScale maxScale),
      do: fail(node, :unsupported_component, "unsupported XSD 1.1 component #{tag}")

  def unsupported(node),
    do: fail(node, :invalid_schema, "unknown XSD component #{node.tag}")

  def fail(node, code, message, details \\ %{}) do
    throw(
      {:xsd_failure,
       Error.new(:schema, code, message,
         format: :xml,
         backend: XMLSchema,
         schema_path: node.path,
         details: details
       )}
    )
  end
end
