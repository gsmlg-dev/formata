defmodule Formata.Schema.XMLSchema.Compiler do
  @moduledoc false

  alias Formata.Schema.XMLSchema.{Model, Names, Node, Simple}
  alias Formata.XML.Element

  @xsd "http://www.w3.org/2001/XMLSchema"
  @xsi "http://www.w3.org/2001/XMLSchema-instance"
  @forms ["qualified", "unqualified"]
  @groups ~w(sequence choice all)
  @occurs ~w(minOccurs maxOccurs)
  @types ~w(simpleType complexType)
  @facets ~w(length minLength maxLength pattern enumeration whiteSpace maxInclusive maxExclusive minInclusive minExclusive totalDigits fractionDigits)

  def compile(root, limits) do
    schema = Node.read(root)
    if schema.tag != "schema", do: invalid(schema, "expected an xs:schema root")
    Node.allow(schema, ~w(targetNamespace elementFormDefault attributeFormDefault version))
    target = schema.attrs["targetNamespace"]

    if target && (target in ["", @xsd, @xsi] or String.contains?(target, [" ", "\t", "\n", "\r"])),
      do: invalid(schema, "invalid or reserved target namespace")

    ids(root, MapSet.new(), [])
    items = Node.children(schema)
    registry = Enum.reduce(items, %{}, &register(&1, &2, target))

    env = %{
      target: target,
      registry: registry,
      cache: %{},
      visiting: MapSet.new(),
      nesting: 0,
      dependency_depth: 0,
      element_form: Node.option(schema, "elementFormDefault", @forms, "unqualified"),
      attribute_form: Node.option(schema, "attributeFormDefault", @forms, "unqualified"),
      limits: limits,
      pending: [],
      remaining: limits.max_components
    }

    # Compilation is eager even for unreachable declarations. Type derivation
    # follows dependencies, while element recursion stays as a symbolic link.
    env =
      Enum.reduce(items, env, fn
        %{tag: "annotation"}, env -> env
        node, env -> elem(lookup(key(node, target), node, env), 1)
      end)

    Enum.each(env.pending, fn decl -> check_constraint(decl, env.cache) end)
    {:ok, env.cache}
  catch
    {:xsd_failure, error} -> {:error, [error]}
  end

  defp ids(element, seen, path) do
    seen =
      if element.name.uri == @xsd do
        Enum.reduce(element.attributes, seen, fn
          %{name: %{uri: nil, local: "id"}, value: value}, acc ->
            id = Node.trim(value)

            if not Names.valid_ncname?(id) or MapSet.member?(acc, id),
              do: invalid(%{path: path}, "invalid or duplicate schema id")

            MapSet.put(acc, id)

          _, acc ->
            acc
        end)
      else
        seen
      end

    if element.name.local in ["documentation", "appinfo"] do
      seen
    else
      element.children
      |> Enum.with_index()
      |> Enum.reduce(seen, fn
        {%Element{} = child, i}, acc -> ids(child, acc, path ++ [:children, i])
        _, acc -> acc
      end)
    end
  end

  defp register(%{tag: "annotation"} = node, entries, _) do
    Node.annotation(node)
    entries
  end

  defp register(node, entries, target) do
    key = key(node, target)

    if Map.has_key?(entries, key),
      do: Node.fail(node, :duplicate_declaration, "duplicate global #{node.tag}")

    Map.put(entries, key, node)
  end

  defp key(node, target) do
    kind =
      case node.tag do
        name when name in @types -> :type
        "element" -> :element
        "attribute" -> :attribute
        _ -> Node.unsupported(node)
      end

    {kind, {target, Node.name(node)}}
  end

  defp lookup({:type, {@xsd, _} = key}, node, env), do: {builtin(node, key), env}

  defp lookup(key, node, env) do
    case Map.fetch(env.cache, key) do
      {:ok, %{depth: depth} = compiled} ->
        {compiled, %{env | dependency_depth: max(env.dependency_depth, depth)}}

      {:ok, compiled} ->
        {compiled, env}

      :error ->
        definition = fetch(env, key, node)

        if MapSet.member?(env.visiting, key),
          do: Node.fail(node, :reference_cycle, "cyclic type derivation")

        visiting = env.visiting
        env = %{env | visiting: MapSet.put(visiting, key)}

        {value, env} =
          case key do
            {:type, _} -> type(definition, env, true)
            {:element, _} -> element(definition, env, true)
            {:attribute, _} -> attribute(definition, env, true)
          end

        {value, %{env | visiting: visiting, cache: Map.put(env.cache, key, value)}}
    end
  end

  defp fetch(env, key, node) do
    Map.get_lazy(env.registry, key, fn ->
      Node.fail(node, :unresolved_reference, "unknown XSD declaration #{inspect(key)}")
    end)
  end

  defp builtin(_, {@xsd, "anyType"}), do: %{kind: :any}

  defp builtin(node, {@xsd, name}) do
    case Simple.builtin(name) do
      {:ok, type} -> type
      :error -> Node.fail(node, :unsupported_type, "unknown or unsupported XSD type #{name}")
    end
  end

  defp reference(node, key, env) do
    case key do
      {@xsd, _} ->
        builtin(node, key)

      _ ->
        fetch(env, {:type, key}, node)
        {:named, key}
    end
  end

  def resolve({:named, key}, cache), do: Map.fetch!(cache, {:type, key})
  def resolve(type, _), do: type

  defp simple(node, text, env) do
    {type, env} = lookup({:type, Node.qname(node, text)}, node, env)
    if type.kind != :simple, do: invalid(node, "expected a simple type")
    {type, env}
  end

  defp type(node, env, global?) do
    keys = if global?, do: ["name"], else: []
    # Check the recursion bound before following dependencies. Retain the
    # computed height too, so changing declaration order or reusing a
    # previously compiled base cannot bypass the same depth limit.
    check_depth(env.nesting + 1, node, env)
    outer = env.dependency_depth
    inner = %{env | nesting: env.nesting + 1, dependency_depth: 0}
    {result, inner} = compile_type(node, keys, charge(inner, node))
    depth = inner.dependency_depth + 1
    check_depth(depth, node, env)

    {%{result | depth: depth},
     %{inner | nesting: env.nesting, dependency_depth: max(outer, depth)}}
  end

  defp check_depth(depth, node, env) do
    if depth > env.limits.max_derivation_depth do
      Node.fail(node, :limit_exceeded, "XSD max_derivation_depth exceeded", %{
        limit: :max_derivation_depth
      })
    end
  end

  defp compile_type(node, keys, env) do
    case node.tag do
      "simpleType" ->
        Node.allow(node, keys)
        simple_type(node, Node.children(node), env)

      "complexType" ->
        Node.allow(node, ["mixed" | keys])
        complex_type(node, Node.children(node), env)

      _ ->
        Node.unsupported(node)
    end
  end

  defp simple_type(_, [%{tag: "restriction"} = node], env) do
    Node.allow(node, ["base"])

    {base, facets, env} =
      case {node.attrs["base"], Node.children(node)} do
        {nil, [%{tag: "simpleType"} = inline | tail]} ->
          {base, env} = type(inline, env, false)
          {base, tail, env}

        {nil, _} ->
          invalid(node, "missing restriction base")

        {name, children} ->
          {base, env} = simple(node, name, env)
          {base, children, env}
      end

    values =
      Enum.map(facets, fn facet ->
        if facet.tag not in @facets, do: Node.unsupported(facet)
        Node.allow(facet, ["value"])
        Node.empty(facet)
        {facet.tag, Node.get!(facet, "value")}
      end)

    env = charge(env, node, length(values))
    type = unwrap(node, Simple.restrict(base, values))
    # Charge generated automata only once, on the restriction that adds
    # them. Small source patterns can expand to thousands of transitions.
    env =
      if type.cost > base.cost do
        states = Enum.sum_by(hd(type.patterns), fn {_, states} -> tuple_size(states) end)
        charge(env, node, states)
      else
        env
      end

    {type, env}
  end

  defp simple_type(_, [%{tag: "list"} = node], env) do
    Node.allow(node, ["itemType"])

    {item, env} =
      case {node.attrs["itemType"], Node.children(node)} do
        {nil, [%{tag: "simpleType"} = child]} -> type(child, env, false)
        {name, []} when is_binary(name) -> simple(node, name, env)
        _ -> invalid(node, "xs:list requires one item type")
      end

    {unwrap(node, Simple.list(item)), env}
  end

  defp simple_type(_, [%{tag: "union"} = node], env) do
    Node.allow(node, ["memberTypes"])

    members =
      String.split(node.attrs["memberTypes"] || "", ~r/[\x20\t\r\n]+/, trim: true, parts: 257)

    if length(members) > 256, do: Node.fail(node, :limit_exceeded, "too many union members")
    {named, env} = Enum.map_reduce(members, env, &simple(node, &1, &2))

    {local, env} =
      Enum.map_reduce(Node.children(node), env, fn
        %{tag: "simpleType"} = child, env -> type(child, env, false)
        child, _env -> Node.unsupported(child)
      end)

    {unwrap(node, Simple.union(named ++ local)), env}
  end

  defp simple_type(node, _, _), do: invalid(node, "expected a restriction, list or union")

  defp element(node, env, global?) do
    keys = if global?, do: [], else: ["form" | @occurs]
    Node.allow(node, ~w(name type default fixed nillable) ++ keys)
    name = declared_name(node, env, :element, global?)

    {type, identity, env} =
      case {node.attrs["type"], Node.children(node)} do
        {nil, []} ->
          {%{kind: :any}, {@xsd, "anyType"}, env}

        {nil, [%{tag: tag} = child]} when tag in @types ->
          {inline, env} = type(child, env, false)
          {inline, node.path, env}

        {text, []} ->
          key = Node.qname(node, text)
          {reference(node, key, env), key, env}

        {_, [child | _]} ->
          Node.unsupported(child)
      end

    decl = %{
      name: name,
      type: type,
      identity: identity,
      nillable: Node.boolean(node, "nillable"),
      path: node.path,
      constraint: constraint(node)
    }

    env = if decl.constraint, do: %{env | pending: [decl | env.pending]}, else: env
    {decl, charge(env, node)}
  end

  defp declared_name(node, env, kind, global?) do
    default = if kind == :element, do: env.element_form, else: env.attribute_form
    ns = if global? or Node.option(node, "form", @forms, default) == "qualified", do: env.target
    {ns, Node.name(node)}
  end

  defp attribute(node, env, global?) do
    use = Node.option(node, "use", ~w(optional required prohibited), "optional")
    local = if global?, do: [], else: ~w(use form)
    value = constraint(node)

    {decl, env} =
      if node.attrs["ref"] && not global? do
        Node.allow(node, ~w(ref use fixed default))
        Node.empty(node)
        key = Node.qname(node, node.attrs["ref"])
        {decl, env} = lookup({:attribute, key}, node, env)

        if match?({:fixed, _}, decl.constraint) and value != nil and
             not same_fixed?(value, decl.constraint, decl.type, node),
           do: invalid(node, "cannot override a fixed global attribute")

        {%{decl | constraint: value || decl.constraint, path: node.path, use: use}, env}
      else
        Node.allow(node, ~w(name type fixed default) ++ local)
        name = declared_name(node, env, :attribute, global?)
        if elem(name, 1) == "xmlns", do: invalid(node, "xmlns is reserved")

        {type, env} =
          case {node.attrs["type"], Node.children(node)} do
            {nil, []} -> {unwrap(node, Simple.builtin("anySimpleType")), env}
            {nil, [%{tag: "simpleType"} = child]} -> type(child, env, false)
            {text, []} -> simple(node, text, env)
            {_, [child | _]} -> Node.unsupported(child)
          end

        {%{name: name, type: type, use: use, path: node.path, constraint: value}, env}
      end

    if use != "optional" and match?({:default, _}, value),
      do: invalid(node, "only optional attributes may have defaults")

    check_constraint(decl, env.cache)
    {decl, charge(env, node)}
  end

  defp same_fixed?({:fixed, a}, {:fixed, b}, type, node),
    do: unwrap(node, Simple.parse(type, a)) == unwrap(node, Simple.parse(type, b))

  defp same_fixed?(_, _, _, _), do: false

  defp constraint(node) do
    case {node.attrs["fixed"], node.attrs["default"]} do
      {nil, nil} -> nil
      {nil, v} -> {:default, v}
      {v, nil} -> {:fixed, v}
      _ -> invalid(node, "fixed and default are mutually exclusive")
    end
  end

  defp check_constraint(%{constraint: nil}, _), do: :ok

  defp check_constraint(%{constraint: {_, value}} = decl, cache) do
    case resolve(decl.type, cache) do
      %{kind: :simple} = type ->
        unwrap(decl, Simple.parse(type, value))

      %{kind: :complex, simple: type} when not is_nil(type) ->
        unwrap(decl, Simple.parse(type, value))

      %{kind: :any} ->
        :ok

      %{mixed: true, model: %{nullable: true}} ->
        :ok

      _ ->
        invalid(decl, "value constraint requires simple or emptiable mixed content")
    end
  end

  defp complex_type(node, [%{tag: tag} = content], env)
       when tag in ["simpleContent", "complexContent"] do
    simple? = tag == "simpleContent"
    Node.allow(content, if(simple?, do: [], else: ["mixed"]))
    mixed = Node.boolean(content, "mixed", Node.boolean(node, "mixed"))

    if simple? and Map.has_key?(node.attrs, "mixed"),
      do: invalid(node, "mixed is invalid on simple content")

    ext =
      case Node.children(content) do
        [%{tag: "extension"} = child] -> child
        [child | _] -> Node.unsupported(child)
        _ -> invalid(content, "missing extension")
      end

    Node.allow(ext, ["base"])
    base_key = Node.qname(ext, Node.get!(ext, "base"))
    {base, env} = lookup({:type, base_key}, ext, env)
    children = Node.children(ext)

    if simple? and Enum.any?(children, &(&1.tag in @groups)),
      do: invalid(ext, "simple content cannot have a particle")

    {model, attrs, env} = parts(ext, children, env)

    {text, combined, inherited} =
      case {simple?, base} do
        {true, %{kind: :simple}} ->
          {base, nil, %{}}

        {true, %{kind: :complex, simple: type}} when not is_nil(type) ->
          {type, nil, base.attrs}

        {false, %{kind: :complex, simple: nil}} ->
          if base.mixed != mixed and base.model != nil and model != nil,
            do: invalid(node, "extension changes content kind")

          {nil, Model.combine(base.model, model, node), base.attrs}

        _ ->
          invalid(ext, "extension has an incompatible base")
      end

    if Enum.any?(attrs, fn {k, _} -> Map.has_key?(inherited, k) end),
      do: invalid(ext, "extension redefines an attribute")

    mixed = if not simple? and model == nil, do: base.mixed, else: mixed
    merged = Map.merge(inherited, attrs)
    complex(node, combined, merged, mixed, text, base_key, env)
  end

  defp complex_type(node, children, env) do
    {model, attrs, env} = parts(node, children, env)
    complex(node, model, attrs, Node.boolean(node, "mixed"), nil, nil, env)
  end

  defp complex(node, model, attrs, mixed, text, base, env) do
    model = if mixed and is_nil(model), do: Model.group("sequence", [], 1, 1, node), else: model
    cost = map_size(attrs) + if(model, do: model.size, else: 0)
    env = charge(env, node, cost)
    Model.check(model, env.registry, node)

    {%{
       kind: :complex,
       model: model,
       attrs: attrs,
       mixed: mixed,
       simple: text,
       base: base,
       depth: 0
     }, env}
  end

  defp parts(_node, children, env) do
    {model, rest, env} =
      case children do
        [%{tag: tag} = group | rest] when tag in @groups ->
          {model, env} = group(group, env)
          # An absent or empty top-level particle gives empty content.
          # Whitespace is significant in an empty complex type.
          empty = model.max == 0 or (model.members == [] and model.nullable)
          {if(empty, do: nil, else: model), rest, env}

        _ ->
          {nil, children, env}
      end

    {attrs, env} =
      Enum.reduce(rest, {%{}, env}, fn
        %{tag: "attribute"} = child, {attrs, env} ->
          {attr, env} = attribute(child, env, false)
          if Map.has_key?(attrs, attr.name), do: invalid(child, "duplicate attribute declaration")
          {Map.put(attrs, attr.name, attr), env}

        child, _ ->
          Node.unsupported(child)
      end)

    {model, attrs, env}
  end

  defp group(node, env) do
    Node.allow(node, @occurs)
    {min, max} = bounds(node)
    all? = node.tag == "all"
    if all? and max != 1, do: invalid(node, "xs:all must have maxOccurs=1")

    {members, env} =
      Enum.map_reduce(Node.children(node), env, fn
        %{tag: "element"} = child, env ->
          {lo, hi} = bounds(child)
          if all? and hi not in [0, 1], do: invalid(child, "xs:all elements cannot repeat")

          {decl, env} =
            if child.attrs["ref"] do
              Node.allow(child, ["ref" | @occurs])
              Node.empty(child)
              name = Node.qname(child, child.attrs["ref"])
              fetch(env, {:element, name}, child)
              {%{name: name, ref: true, path: child.path}, env}
            else
              element(child, env, false)
            end

          {Model.leaf(decl, lo, hi), env}

        %{tag: tag} = child, env when tag in ["sequence", "choice"] and not all? ->
          group(child, env)

        child, _ ->
          Node.unsupported(child)
      end)

    {Model.group(node.tag, members, min, max, node), env}
  end

  defp bounds(node) do
    min = natural(node, node.attrs["minOccurs"] || "1")

    max =
      case node.attrs["maxOccurs"] do
        "unbounded" -> :unbounded
        val -> natural(node, val || "1")
      end

    if max != :unbounded and max < min, do: invalid(node, "maxOccurs is smaller than minOccurs")
    {min, max}
  end

  defp natural(node, text) do
    case Simple.Numbers.decimal(text, true) do
      {:ok, {:decimal, 1, "", ""}} ->
        0

      {:ok, {:decimal, 1, digits, ""}} when byte_size(digits) <= 18 ->
        String.to_integer(digits)

      {:ok, {:decimal, 1, _, _}} ->
        Node.fail(node, :limit_exceeded, "occurrence bound exceeds 18 digits")

      _ ->
        invalid(node, "invalid occurrence bound")
    end
  end

  defp unwrap(_, {:ok, value}), do: value
  defp unwrap(node, {:error, code, message}), do: Node.fail(node, code, message)
  defp invalid(node, message), do: Node.fail(node, :invalid_schema, message)

  defp charge(env, node, amount \\ 1) do
    if amount > env.remaining,
      do:
        Node.fail(node, :limit_exceeded, "XSD max_components exceeded", %{limit: :max_components})

    %{env | remaining: env.remaining - amount}
  end
end
