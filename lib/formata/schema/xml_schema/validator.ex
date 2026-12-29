defmodule Formata.Schema.XMLSchema.Validator do
  @moduledoc false

  alias Formata.Error
  alias Formata.Schema.XMLSchema
  alias Formata.Schema.XMLSchema.{Compiler, Model, Node, Simple}
  alias Formata.XML.{CDATA, Element, Namespaces}

  @xsi "http://www.w3.org/2001/XMLSchema-instance"
  @xsd "http://www.w3.org/2001/XMLSchema"

  def validate(root, cache, remaining) do
    name = key(root)
    decl = Map.get(cache, {:element, name})

    if is_nil(decl),
      do: fail([], nil, :unknown_element, "no global declaration for root", %{name: name})

    visit(root, decl, cache, Namespaces.initial(), [], remaining)
    :ok
  catch
    {:invalid_instance, error} -> {:error, [error]}
  end

  defp key(node), do: {node.name.uri, node.name.local}

  defp visit(element, decl, cache, inherited, path, remaining) do
    scope = Node.scope(inherited, element.namespaces)
    attrs = Map.new(Enum.with_index(element.attributes), fn {a, i} -> {key(a), {a.value, i}} end)
    type = actual_type(attrs[{@xsi, "type"}], decl, cache, scope, path)
    nilled = nilled?(attrs[{@xsi, "nil"}], decl, path)
    rules = Map.get(type, :attrs, %{})
    remaining = charge(remaining, 1 + map_size(attrs) + map_size(rules), path, decl)
    check_attrs(attrs, rules, type.kind, cache, path, decl)

    {items, text} = content(element.children)

    cond do
      nilled ->
        if items != [] or text != "" or match?({:fixed, _}, decl.constraint),
          do:
            fail(
              path,
              decl,
              :nil_content,
              "nilled element must be empty and cannot have a fixed value"
            )

        remaining

      type.kind == :simple or (type.kind == :complex and type.simple != nil) ->
        if items != [] do
          {_, _, index} = hd(items)

          fail(
            path ++ [:children, index],
            decl,
            :unexpected_element,
            "simple content cannot have child elements"
          )
        end

        simple = if type.kind == :simple, do: type, else: type.simple
        value = if text == "" and decl.constraint != nil, do: elem(decl.constraint, 1), else: text
        check_value(simple, value, decl, path)
        remaining

      true ->
        check_text(type, decl, items, text, path)
        {matches, remaining} = match_children(type, items, path, decl, remaining)

        Enum.reduce(matches, remaining, fn {child, {name, element, index}}, budget ->
          child =
            case child do
              %{ref: true} ->
                Map.fetch!(cache, {:element, name})

              :lax ->
                Map.get(cache, {:element, name}, %{
                  type: %{kind: :any},
                  identity: {@xsd, "anyType"},
                  nillable: true,
                  constraint: nil,
                  path: nil
                })

              local ->
                local
            end

          visit(element, child, cache, scope, path ++ [:children, index], budget)
        end)
    end
  end

  defp content(children) do
    {items, text} =
      children
      |> Enum.with_index()
      |> Enum.reduce({[], []}, fn
        {%Element{} = element, i}, {items, text} -> {[{key(element), element, i} | items], text}
        {%CDATA{value: value}, _}, {items, text} -> {items, [value | text]}
        {value, _}, {items, text} when is_binary(value) -> {items, [value | text]}
        _, acc -> acc
      end)

    {Enum.reverse(items), text |> Enum.reverse() |> IO.iodata_to_binary()}
  end

  defp check_text(%{mixed: false, model: model}, decl, _, text, path) do
    if text != "" and (is_nil(model) or Node.trim(text) != ""),
      do: fail(path, decl, :unexpected_text, "character data is not allowed here")
  end

  defp check_text(_, %{constraint: {:fixed, value}} = decl, items, text, path) do
    if items != [] or text not in ["", value],
      do: fail(path, decl, :fixed, "content differs from the fixed value")
  end

  defp check_text(_, _, _, _, _), do: :ok

  defp match_children(%{kind: :any}, items, _, _, remaining),
    do: {Enum.map(items, &{:lax, &1}), remaining}

  defp match_children(type, items, path, decl, remaining) do
    Model.match(type.model, items, remaining)
  catch
    {:model_error, code, index, particle, details} ->
      at = if is_nil(index), do: path, else: path ++ [:children, index]

      message =
        case code do
          :missing_element -> "missing required element"
          :unexpected_element -> "unexpected child element"
          :limit_exceeded -> "XSD max_operations exceeded"
        end

      fail(at, particle || decl, code, message, details)
  end

  defp actual_type(nil, decl, cache, _, _), do: Compiler.resolve(decl.type, cache)

  defp actual_type({text, i}, decl, cache, scope, path) do
    at = path ++ [:attributes, i]

    with {:ok, name} <- Node.expand(Node.trim(text), scope),
         type when not is_nil(type) <- find_type(name, cache),
         true <- decl.identity == {@xsd, "anyType"} or derived?(name, decl.identity, cache) do
      type
    else
      _ ->
        fail(at, decl, :invalid_xsi_type, "unknown or unsupported xsi:type for this declaration")
    end
  end

  defp find_type({@xsd, "anyType"}, _), do: %{kind: :any}

  defp find_type({@xsd, name}, _) do
    case Simple.builtin(name) do
      {:ok, type} -> type
      :error -> nil
    end
  end

  defp find_type(name, cache), do: Map.get(cache, {:type, name})

  defp derived?(name, name, _), do: true

  defp derived?(name, target, cache) do
    case Map.get(cache, {:type, name}) do
      %{base: base} when not is_nil(base) -> derived?(base, target, cache)
      _ -> false
    end
  end

  defp nilled?(nil, _, _), do: false

  defp nilled?({text, i}, decl, path) do
    at = path ++ [:attributes, i]
    if not decl.nillable, do: fail(at, decl, :not_nillable, "element does not allow xsi:nil")

    case Node.trim(text) do
      v when v in ["true", "1"] -> true
      v when v in ["false", "0"] -> false
      _ -> fail(at, decl, :invalid_nil, "expected a boolean for xsi:nil")
    end
  end

  defp check_attrs(attrs, rules, kind, cache, path, decl) do
    Enum.each(rules, fn {name, rule} ->
      if rule.use == "required" and not Map.has_key?(attrs, name),
        do: fail(path, rule, :required, "missing required attribute", %{name: name})
    end)

    Enum.each(attrs, fn
      {{@xsi, local}, _}
      when local in ["type", "nil", "schemaLocation", "noNamespaceSchemaLocation"] ->
        :ok

      {name, {text, i}} ->
        rule = if kind == :any, do: cache[{:attribute, name}], else: rules[name]
        at = path ++ [:attributes, i]

        case rule do
          nil when kind == :any ->
            :ok

          nil ->
            fail(at, decl, :unexpected_attribute, "undeclared attribute", %{name: name})

          %{use: "prohibited"} ->
            fail(at, rule, :prohibited, "prohibited attribute", %{name: name})

          _ ->
            check_value(rule.type, text, rule, at)
        end
    end)
  end

  defp check_value(type, text, decl, path) do
    value = parse(type, text, decl, path)

    case decl.constraint do
      {:fixed, fixed} ->
        if value != parse(type, fixed, decl, path),
          do: fail(path, decl, :fixed, "value differs from the fixed value")

      _ ->
        :ok
    end
  end

  defp parse(type, text, decl, path) do
    case Simple.parse(type, text) do
      {:ok, value} -> value
      {:error, code, msg} -> fail(path, decl, code, msg)
    end
  end

  defp charge(remaining, cost, _, _) when remaining >= cost, do: remaining - cost

  defp charge(_, _, path, decl),
    do:
      fail(path, decl, :limit_exceeded, "XSD max_operations exceeded", %{limit: :max_operations})

  defp fail(path, decl, code, message, details \\ %{}) do
    error =
      Error.new(:validation, code, message,
        format: :xml,
        backend: XMLSchema,
        path: path,
        schema_path: decl && decl.path,
        details: details
      )

    throw({:invalid_instance, error})
  end
end
