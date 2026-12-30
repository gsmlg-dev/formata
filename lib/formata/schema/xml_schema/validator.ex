defmodule Formata.Schema.XMLSchema.Validator do
  @moduledoc false

  alias Formata.Error
  alias Formata.Schema.XMLSchema

  alias Formata.Schema.XMLSchema.{
    Compiler,
    Derivation,
    Identity,
    IDs,
    Model,
    Node,
    Simple,
    Wildcard
  }

  alias Formata.XML.{CDATA, Element, Namespaces}

  @xsi "http://www.w3.org/2001/XMLSchema-instance"
  @xsd "http://www.w3.org/2001/XMLSchema"

  def validate(root, cache, limits) do
    name = key(root)

    decl =
      Map.get(cache, {:element, name}) ||
        if limits.allow_xsi_type_root and Enum.any?(root.attributes, &(key(&1) == {@xsi, "type"})),
          do: implicit(nil)

    if is_nil(decl),
      do: fail([], nil, :unknown_element, "no global declaration for root", %{name: name})

    {remaining, projected} =
      visit(root, decl, cache, Namespaces.initial(), [], limits.max_operations)

    if projected, do: IDs.projected(projected, remaining, limits.unparsed_entities)
    :ok
  catch
    {:invalid_instance, error} -> {:error, [error]}
  end

  defp key(node), do: {node.name.uri, node.name.local}

  defp visit(element, decl, cache, inherited, path, remaining) do
    if Map.get(decl, :abstract, false),
      do: fail(path, decl, :abstract_element, "abstract element cannot occur directly")

    scope = Node.scope(inherited, element.namespaces)
    attrs = Map.new(Enum.with_index(element.attributes), fn {a, i} -> {key(a), {a.value, i}} end)
    type = actual_type(attrs[{@xsi, "type"}], decl, cache, scope, path)

    if Map.get(type, :abstract, false),
      do: fail(path, decl, :abstract_type, "abstract type requires a concrete xsi:type")

    nilled = nilled?(attrs[{@xsi, "nil"}], decl, path)
    rules = Map.get(type, :attrs, %{})
    remaining = charge(remaining, 1 + map_size(attrs) + map_size(rules), path, decl)
    parsed = check_attrs(attrs, rules, type, cache, path, decl, scope, nilled)

    {items, text} = content(element.children)

    simple = if type.kind == :simple, do: type, else: Map.get(type, :simple)

    {remaining, value, children} =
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

          {remaining, if(simple, do: :nilled, else: :complex), []}

        simple ->
          if items != [] do
            {_, _, index} = hd(items)

            fail(
              path ++ [:children, index],
              decl,
              :unexpected_element,
              "simple content cannot have child elements"
            )
          end

          cost = if decl.constraint, do: div(byte_size(elem(decl.constraint, 1)), 32), else: 0
          remaining = charge(remaining, cost, path, decl)

          # XSD 1.0 §3.3.4. Empty content takes the constraint's lexical
          # form in the instance context. Supplied text compares typed values.
          parsed =
            if text == "" and decl.constraint != nil,
              do: parse(simple, elem(decl.constraint, 1), decl, path, scope),
              else: check_value(simple, text, decl, path, scope)

          {remaining, parsed, []}

        true ->
          check_text(type, decl, items, text, path)
          {matches, remaining} = match_children(type, items, path, decl, remaining)

          {remaining, children} =
            Enum.reduce(matches, {remaining, []}, fn {child, {name, element, index}},
                                                     {budget, acc} ->
              at = path ++ [:children, index]

              {budget, projected} =
                case declaration(child, name, element, at, cache) do
                  :skip -> Identity.skipped(element, at, budget)
                  resolved -> visit(element, resolved, cache, scope, at, budget)
                end

              {budget, if(projected, do: [projected | acc], else: acc)}
            end)

          {remaining, :complex, Enum.reverse(children)}
      end

    if cache[:identities] || children != [] || IDs.value?(value) || map_size(parsed) > 0 do
      Identity.project(decl, key(element), path, parsed, value, children, remaining)
    else
      {remaining, nil}
    end
  end

  defp declaration(%{ref: true}, name, _, _, cache), do: Map.fetch!(cache, {:element, name})
  defp declaration(%{kind: :wildcard, process: :skip}, _, _, _, _), do: :skip

  defp declaration(%{kind: :wildcard} = rule, name, element, path, cache) do
    declared = cache[{:element, name}]

    if not is_nil(declared) or rule.process == :lax or
         Enum.any?(element.attributes, &(key(&1) == {@xsi, "type"})) do
      declared || implicit(rule.path)
    else
      fail(
        path,
        rule,
        :unknown_element,
        "strict wildcard requires an element declaration or xsi:type",
        %{name: name}
      )
    end
  end

  defp declaration(:lax, name, _, _, cache), do: cache[{:element, name}] || implicit(nil)
  defp declaration(local, _, _, _, _), do: local

  defp implicit(path),
    do: %{
      type: %{kind: :any},
      identity: {@xsd, "anyType"},
      nillable: true,
      constraint: nil,
      path: path
    }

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

    base = Compiler.resolve(decl.type, cache)
    blocked = Map.get(decl, :block, []) ++ Map.get(base, :block, [])

    with {:ok, name} <- Node.expand(Node.trim(text), scope),
         type when not is_nil(type) <- find_type(name, cache),
         false <- Simple.needs_enumeration?(type),
         true <- Derivation.compatible?(type, base, blocked) do
      type
    else
      _ ->
        fail(at, decl, :invalid_xsi_type, "unknown or unsupported xsi:type for this declaration")
    end
  end

  defp find_type({@xsd, "anyType"}, _), do: %{kind: :any}

  defp find_type({@xsd, name}, cache) do
    case Simple.builtin(name, cache.lexical_mode) do
      {:ok, type} -> type
      :error -> Map.get(cache, {:type, {@xsd, name}})
    end
  end

  defp find_type(name, cache), do: Map.get(cache, {:type, name})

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

  defp check_attrs(attrs, rules, type, cache, path, decl, scope, nilled) do
    initial =
      Enum.reduce(rules, %{}, fn {name, rule}, acc ->
        cond do
          Map.has_key?(attrs, name) ->
            acc

          rule.use == "required" ->
            fail(path, rule, :required, "missing required attribute", %{name: name})

          rule.use != "prohibited" && rule.constraint &&
              (cache[:identities] || IDs.typed?(rule.type)) ->
            Map.put(acc, name, rule.typed_constraint)

          true ->
            acc
        end
      end)

    wildcard = Map.get(type, :wildcard)

    {parsed, _} =
      Enum.reduce(attrs, {initial, Map.get(type, :has_id, false)}, fn {name, {text, i}},
                                                                      {acc, has_id} ->
        at = path ++ [:attributes, i]

        {value, wildcard_id} =
          case name do
            {@xsi, "nil"} ->
              {nilled, false}

            {@xsi, "type"} ->
              {:ok, {ns, local}} = Node.expand(Node.trim(text), scope)
              {{:qname, ns, local}, false}

            {@xsi, hint} when hint in ["schemaLocation", "noNamespaceSchemaLocation"] ->
              {:untyped, false}

            _ ->
              rule =
                cond do
                  Map.has_key?(rules, name) and
                      (rules[name].use != "prohibited" or not Wildcard.allows?(wildcard, name)) ->
                    rules[name]

                  type.kind == :any ->
                    cache[{:attribute, name}]

                  not Wildcard.allows?(wildcard, name) ->
                    fail(at, decl, :unexpected_attribute, "undeclared attribute", %{name: name})

                  wildcard.process == :skip ->
                    nil

                  wildcard.process == :lax ->
                    cache[{:attribute, name}]

                  true ->
                    cache[{:attribute, name}] ||
                      fail(
                        at,
                        wildcard,
                        :unexpected_attribute,
                        "strict wildcard requires an attribute declaration",
                        %{name: name}
                      )
                end

              case rule do
                nil ->
                  {:untyped, false}

                %{use: "prohibited"} ->
                  fail(at, rule, :prohibited, "prohibited attribute", %{name: name})

                _ ->
                  {check_value(rule.type, text, rule, at, scope),
                   (not Map.has_key?(rules, name) or rules[name].use == "prohibited") and
                     IDs.id?(rule.type)}
              end
          end

        if wildcard_id and has_id,
          do:
            fail(at, decl, :multiple_id_attributes, "only one ID attribute is allowed", %{
              name: name
            })

        acc = if cache[:identities] || IDs.value?(value), do: Map.put(acc, name, value), else: acc
        {acc, wildcard_id or has_id}
      end)

    parsed
  end

  defp check_value(type, text, decl, path, scope) do
    value = parse(type, text, decl, path, scope)

    case decl.constraint do
      {:fixed, fixed} ->
        expected =
          Map.get_lazy(decl, :typed_constraint, fn ->
            parse(type, fixed, decl, path, decl.value_scope)
          end)

        if value != expected,
          do: fail(path, decl, :fixed, "value differs from the fixed value")

      _ ->
        :ok
    end

    value
  end

  defp parse(type, text, decl, path, scope) do
    case Simple.parse(type, text, scope) do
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
