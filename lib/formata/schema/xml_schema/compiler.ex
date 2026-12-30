defmodule Formata.Schema.XMLSchema.Compiler do
  @moduledoc false

  alias Formata.Schema.XMLSchema.{
    Derivation,
    Documents,
    Identity,
    IDs,
    Model,
    Node,
    Notation,
    Redefine,
    Simple,
    Substitution,
    Wildcard
  }

  @xsd "http://www.w3.org/2001/XMLSchema"
  @forms ["qualified", "unqualified"]
  @groups ~w(sequence choice all)
  @occurs ~w(minOccurs maxOccurs)
  @types ~w(simpleType complexType)
  @facets ~w(length minLength maxLength pattern enumeration whiteSpace maxInclusive maxExclusive minInclusive minExclusive totalDigits fractionDigits)

  def compile(root, size, limits, read) do
    items = Documents.collect(root, size, limits, read)
    registry = Enum.reduce(items, %{}, &register(&1, &2, &1.context.target))

    env = %{
      identities: %{},
      notations: MapSet.new(for {{:notation, name}, _} <- registry, do: name),
      restrictions: [],
      registry: registry,
      cache: %{},
      visiting: MapSet.new(),
      nesting: 0,
      dependency_depth: 0,
      limits: limits,
      pending: [],
      inline_types: [],
      element_types: %{},
      remaining: limits.max_components
    }

    # The first pass resolves types even for recursive elements. If any
    # substitutions are legal, rebuild particle indexes with the final set of
    # names, so determinism and restriction checks see the same set as validation.
    affiliated = Enum.any?(items, &Map.has_key?(&1.attrs, "substitutionGroup"))
    first = compile_items(items, env, if(affiliated, do: nil, else: %{}))

    env =
      if affiliated do
        {groups, left} = Substitution.groups(first.cache, first.remaining)
        types = for {{:element, name}, decl} <- first.cache, into: %{}, do: {name, decl.identity}

        compile_items(
          items,
          %{env | element_types: types, remaining: env.remaining - (first.remaining - left)},
          groups
        )
      else
        first
      end

    Enum.each(env.pending, fn decl -> check_constraint(decl, env.cache) end)
    Identity.check(env.identities)
    Redefine.check(items, env.cache)

    Enum.each(env.restrictions, fn {node, type, base} ->
      Derivation.check(node, type, base, env.cache)
    end)

    cache =
      if map_size(env.identities) == 0, do: env.cache, else: Map.put(env.cache, :identities, true)

    {:ok, Map.put(cache, :lexical_mode, limits.lexical_mode)}
  catch
    {:xsd_failure, error} -> {:error, [error]}
  end

  defp compile_items(items, env, groups) do
    Enum.reduce(items, Map.put(env, :groups, groups), fn node, env ->
      elem(lookup(key(node, node.context.target), node, env), 1)
    end)
    |> compile_inline_types()
  end

  # An element boundary permits structural recursion. Its anonymous type
  # may derive from the surrounding named type or reuse an enclosing
  # model group. Finish those declarations before following these links.
  # Every declaration still compiles once, even when unreachable.
  defp compile_inline_types(%{inline_types: []} = env), do: env

  defp compile_inline_types(%{inline_types: [{key, node} | rest]} = env) do
    {compiled, env} = type(node, %{env | inline_types: rest}, false)
    compile_inline_types(%{env | cache: Map.put(env.cache, key, compiled)})
  end

  defp register(node, entries, target) do
    key = key(node, target)

    if Map.has_key?(entries, key) or reserved_type?(key),
      do: Node.fail(node, :duplicate_declaration, "duplicate global #{node.tag}")

    Map.put(entries, key, node)
  end

  # A schema may use the schema namespace, but built-in types are
  # already declared there and cannot be shadowed.
  defp reserved_type?({:type, {@xsd, name}}) when is_binary(name),
    do: name == "anyType" or Simple.builtin(name) != :error

  defp reserved_type?(_), do: false

  defp key(node, target) do
    kind =
      case node.tag do
        name when name in @types -> :type
        "element" -> :element
        "attribute" -> :attribute
        "attributeGroup" -> :attribute_group
        "group" -> :group
        "notation" -> :notation
        _ -> Node.unsupported(node)
      end

    {kind, Redefine.name(node, target)}
  end

  defp lookup({:type, {@xsd, _} = key}, node, env)
       when not is_map_key(env.registry, {:type, key}),
       do: {builtin(node, key, env), env}

  defp lookup(key, node, env) do
    key = Redefine.reference(node, key)

    case Map.fetch(env.cache, key) do
      {:ok, %{depth: depth} = compiled} ->
        {compiled, %{env | dependency_depth: max(env.dependency_depth, depth)}}

      {:ok, compiled} ->
        {compiled, env}

      :error ->
        definition = fetch(env, key, node)

        if MapSet.member?(env.visiting, key),
          do: Node.fail(node, :reference_cycle, "cyclic schema dependency")

        visiting = env.visiting
        env = %{env | visiting: MapSet.put(visiting, key)}

        {value, env} =
          case key do
            {:type, _} -> type(definition, env, true)
            {:notation, _} -> {Notation.compile(definition), charge(env, definition)}
            {:element, _} -> element(definition, env, true)
            {:attribute, _} -> attribute(definition, env, true)
            {:attribute_group, _} -> dependency(definition, env, &attribute_group/2)
            {:group, _} -> dependency(definition, env, &named_group/2)
          end

        {value, %{env | visiting: visiting, cache: Map.put(env.cache, key, value)}}
    end
  end

  defp fetch(env, key, node) do
    Map.get_lazy(env.registry, key, fn ->
      Node.fail(node, :unresolved_reference, "unknown XSD declaration #{inspect(key)}")
    end)
  end

  defp builtin(_, {@xsd, "anyType"}, _), do: %{kind: :any}

  defp builtin(node, {@xsd, name}, env) do
    case Simple.builtin(name, env.limits.lexical_mode) do
      {:ok, type} -> type
      :error -> Node.fail(node, :unresolved_reference, "unknown XSD 1.0 type #{name}")
    end
  end

  defp reference(node, key, env) do
    case key do
      {@xsd, _} when not is_map_key(env.registry, {:type, key}) ->
        builtin(node, key, env)

      _ ->
        fetch(env, {:type, key}, node)
        {:named, key}
    end
  end

  def resolve({:named, key}, cache), do: Map.fetch!(cache, {:type, key})
  def resolve({:inline, _, _} = key, cache), do: Map.fetch!(cache, key)
  def resolve(type, _), do: type

  defp simple(node, text, env) do
    {type, env} = lookup({:type, Node.qname(node, text)}, node, env)
    if type.kind != :simple, do: invalid(node, "expected a simple type")
    {type, env}
  end

  # Charge type and group dependencies by height so a cached definition
  # has the same cost as a forward reference. Bound descent before recursion.
  defp dependency(node, env, build) do
    check_depth(env.nesting + 1, node, env)
    inner = %{env | nesting: env.nesting + 1, dependency_depth: 0}
    {value, inner} = build.(node, inner)
    depth = inner.dependency_depth + 1
    check_depth(depth, node, env)
    outer = %{inner | nesting: env.nesting, dependency_depth: max(env.dependency_depth, depth)}
    {Map.put(value, :depth, depth), outer}
  end

  defp type(node, env, global?) do
    keys = if global?, do: ["name"], else: []
    {result, env} = dependency(node, env, &compile_type(&1, keys, charge(&2, &1)))

    identity =
      if global?,
        do: Redefine.name(node, node.context.target),
        else: {:anonymous, node.context.target, node.path}

    methods =
      if result.kind == :simple, do: ~w(restriction list union), else: ~w(restriction extension)

    final = Node.methods(node, "final", methods, node.context.final)

    block =
      if result.kind == :complex,
        do: Node.methods(node, "block", methods, node.context.block),
        else: []

    result = Map.merge(result, %{identity: identity, final: final})

    result =
      if result.kind == :complex,
        do: Map.merge(result, %{block: block, abstract: Node.boolean(node, "abstract")}),
        else: result

    {result, env}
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
        Node.allow(node, if(keys == [], do: [], else: ["final" | keys]))
        simple_type(node, Node.children(node), env)

      "complexType" ->
        Node.allow(
          node,
          if(keys == [], do: ["mixed"], else: ~w(mixed abstract block final) ++ keys)
        )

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

    restrict(node, base, facets, env)
  end

  defp simple_type(_, [%{tag: "list"} = node], env) do
    Node.allow(node, ["itemType"])

    {item, env} =
      case {node.attrs["itemType"], Node.children(node)} do
        {nil, [%{tag: "simpleType"} = child]} -> type(child, env, false)
        {name, []} when is_binary(name) -> simple(node, name, env)
        _ -> invalid(node, "xs:list requires one item type")
      end

    Derivation.permit!(item, "list", node)
    {unwrap(node, Simple.list(item, env.notations)), env}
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

    Enum.each(named ++ local, &Derivation.permit!(&1, "union", node))
    {unwrap(node, Simple.union(named ++ local, env.notations)), env}
  end

  defp simple_type(node, _, _), do: invalid(node, "expected a restriction, list or union")

  defp restrict(node, base, facets, env) do
    Derivation.permit!(base, "restriction", node)

    values =
      Enum.map(facets, fn facet ->
        if facet.tag not in @facets, do: Node.unsupported(facet)
        keys = if facet.tag in ["pattern", "enumeration"], do: ["value"], else: ["value", "fixed"]
        Node.allow(facet, keys)
        Node.empty(facet)
        value = Node.get!(facet, "value")

        if facet.tag == "enumeration",
          do: {facet.tag, {value, facet, env.registry}},
          else: {facet.tag, value}
      end)

    env = charge(env, node, length(values))
    fixed = for f <- facets, Node.boolean(f, "fixed"), do: f.tag
    type = unwrap(node, Simple.restrict(base, values, fixed, env.limits.lexical_mode))
    # Charge generated automata only once, on the restriction that adds
    # them. Small source patterns can expand to thousands of transitions.
    env =
      if type.cost > base.cost do
        states = Enum.sum_by(hd(type.patterns), fn {_, states} -> tuple_size(states) end)
        charge(env, node, states)
      else
        env
      end

    {Derivation.derive(type, base, "restriction"), env}
  end

  defp element(node, env, global?) do
    keys = if global?, do: [], else: ["form" | @occurs]

    Node.allow(
      node,
      ~w(name type default fixed nillable block) ++
        if(global?, do: ~w(abstract final substitutionGroup), else: keys)
    )

    name = declared_name(node, :element, global?)
    head = if text = node.attrs["substitutionGroup"], do: Node.qname(node, text)

    {parent, env} =
      if head do
        check_depth(MapSet.size(env.visiting), node, env)
        {parent, env} = lookup({:element, head}, node, env)
        check_depth(parent.affiliation_depth + 1, node, env)
        {parent, env}
      else
        {nil, env}
      end

    {content, ids} = Enum.split_while(Node.children(node), &(&1.tag in @types))
    for child <- ids, child.tag not in ["key", "keyref", "unique"], do: Node.unsupported(child)
    {constraints, registry, cost} = Identity.compile(ids, node.context.target, env.identities)
    env = charge(%{env | identities: registry}, node, cost)

    {type, identity, env} =
      case {node.attrs["type"], content} do
        {nil, []} when not is_nil(parent) ->
          {parent.type, parent.identity, env}

        {nil, []} ->
          {%{kind: :any}, {@xsd, "anyType"}, env}

        {nil, [%{tag: "complexType"} = child]} when not global? ->
          key = {:inline, child.context.target, child.path}
          {key, node.path, %{env | inline_types: [{key, child} | env.inline_types]}}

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
      head: head,
      final: Node.methods(node, "final", ~w(extension restriction), node.context.final),
      affiliation_depth: if(parent, do: parent.affiliation_depth + 1, else: 0),
      type: type,
      identity: identity,
      constraints: constraints,
      block:
        Node.methods(node, "block", ~w(extension restriction substitution), node.context.block),
      abstract: Node.boolean(node, "abstract"),
      nillable: Node.boolean(node, "nillable"),
      path: node.path,
      constraint: constraint(node),
      value_scope: value_scope(node)
    }

    env = %{env | pending: [decl | env.pending]}
    {decl, charge(env, node)}
  end

  defp declared_name(node, kind, global?) do
    default =
      if kind == :element, do: node.context.element_form, else: node.context.attribute_form

    ns =
      if global? or Node.option(node, "form", @forms, default) == "qualified",
        do: node.context.target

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
             not same_fixed?(value, decl, node),
           do: invalid(node, "cannot override a fixed global attribute")

        scope = if value, do: node.scope, else: decl.value_scope

        {%{
           decl
           | constraint: value || decl.constraint,
             value_scope: scope,
             path: node.path,
             use: use
         }, env}
      else
        Node.allow(node, ~w(name type fixed default) ++ local)
        name = declared_name(node, :attribute, global?)
        if elem(name, 1) == "xmlns", do: invalid(node, "xmlns is reserved")

        if elem(name, 0) == "http://www.w3.org/2001/XMLSchema-instance",
          do: invalid(node, "attribute declarations cannot target the instance namespace")

        {type, env} =
          case {node.attrs["type"], Node.children(node)} do
            {nil, []} -> {unwrap(node, Simple.builtin("anySimpleType")), env}
            {nil, [%{tag: "simpleType"} = child]} -> type(child, env, false)
            {text, []} -> simple(node, text, env)
            {_, [child | _]} -> Node.unsupported(child)
          end

        {%{
           name: name,
           type: type,
           use: use,
           path: node.path,
           constraint: value,
           value_scope: value_scope(node)
         }, env}
      end

    if use != "optional" and match?({:default, _}, value),
      do: invalid(node, "only optional attributes may have defaults")

    # Reuse typed defaults across instances and repeated element occurrences.
    typed = check_constraint(decl, env.cache)
    {Map.merge(decl, %{typed_constraint: typed, depth: decl.type.depth}), charge(env, node)}
  end

  defp value_scope(node), do: if(node.attrs["fixed"] || node.attrs["default"], do: node.scope)

  defp same_fixed?({:fixed, value}, decl, node),
    do: unwrap(node, Simple.parse(decl.type, value, node.scope)) == decl.typed_constraint

  defp same_fixed?(_, _, _), do: false

  defp constraint(node) do
    case {node.attrs["fixed"], node.attrs["default"]} do
      {nil, nil} -> nil
      {nil, v} -> {:default, v}
      {v, nil} -> {:fixed, v}
      _ -> invalid(node, "fixed and default are mutually exclusive")
    end
  end

  defp check_constraint(decl, cache) do
    type = resolve(decl.type, cache)

    if Simple.needs_enumeration?(type),
      do: invalid(decl, "NOTATION declarations require an enumeration")

    if decl.constraint, do: constraint_value(decl, type, elem(decl.constraint, 1))
  end

  defp constraint_value(decl, type, value) do
    if IDs.id?(type), do: invalid(decl, "ID values cannot be fixed or defaulted")

    case type do
      %{kind: :simple} = type ->
        unwrap(decl, Simple.parse(type, value, decl.value_scope))

      %{kind: :complex, simple: type} when not is_nil(type) ->
        unwrap(decl, Simple.parse(type, value, decl.value_scope))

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

    step =
      case Node.children(content) do
        [%{tag: name} = child] when name in ["extension", "restriction"] -> child
        [child | _] -> Node.unsupported(child)
        _ -> invalid(content, "missing type derivation")
      end

    Node.allow(step, ["base"])
    key = Node.qname(step, Node.get!(step, "base"))
    {base, env} = lookup({:type, key}, step, env)
    Derivation.permit!(base, step.tag, step)
    children = Node.children(step)

    {text, children, env} =
      if simple?, do: simple_content(step, base, children, env), else: {nil, children, env}

    {model, attrs, wildcard, env} = parts(step, children, env, not simple?)

    # An extension with empty effective content inherits the complete
    # content type, including a complex base with simple content (§3.4.2).
    {simple?, text} =
      if not simple? and step.tag == "extension" and is_nil(model) and not mixed and
           not is_nil(Map.get(base, :simple)),
         do: {true, base.simple},
         else: {simple?, text}

    {model, attrs, wildcard, mixed} =
      case step.tag do
        "extension" ->
          extend(step, base, model, attrs, wildcard, mixed, simple?)

        "restriction" ->
          if base.kind == :simple or (not simple? and Map.get(base, :simple) != nil),
            do: invalid(step, "restriction has an incompatible base")

          inherited = Map.get(base, :attrs, %{})
          {model, Map.merge(inherited, attrs), wildcard, mixed}
      end

    {result, env} = complex(node, model, attrs, wildcard, mixed, text, env)
    result = Derivation.derive(result, base, step.tag)

    if step.tag == "restriction" do
      {result, %{env | restrictions: [{step, result, base} | env.restrictions]}}
    else
      {result, env}
    end
  end

  defp complex_type(node, children, env) do
    {model, attrs, wildcard, env} = parts(node, children, env, true)
    complex(node, model, attrs, wildcard, Node.boolean(node, "mixed"), nil, env)
  end

  defp simple_content(%{tag: "extension"} = node, base, children, env) do
    case base do
      %{kind: :simple} -> {base, children, env}
      %{simple: type} when not is_nil(type) -> {type, children, env}
      _ -> invalid(node, "simple content requires a simple base or simple content")
    end
  end

  defp simple_content(node, base, children, env) do
    inherited = Map.get(base, :simple)

    {simple, rest, env} =
      case children do
        [%{tag: "simpleType"} = inline | rest] ->
          {t, env} = type(inline, env, false)

          unless (inherited && Derivation.compatible?(t, inherited, [])) ||
                   match?(%{mixed: true, model: %{nullable: true}}, base) || base.kind == :any,
                 do: invalid(inline, "simple type does not restrict the base content")

          {t, rest, env}

        _ when not is_nil(inherited) ->
          {inherited, children, env}

        _ ->
          invalid(node, "simple content restriction requires a complex base with simple content")
      end

    {facets, attrs} = Enum.split_while(rest, &(&1.tag in @facets))
    {simple, env} = if facets == [], do: {simple, env}, else: restrict(node, simple, facets, env)
    {simple, attrs, env}
  end

  defp extend(node, base, model, attrs, wildcard, mixed, simple?) do
    inherited = Map.reject(Map.get(base, :attrs, %{}), fn {_, a} -> a.use == "prohibited" end)

    if Enum.any?(attrs, fn {k, _} -> Map.has_key?(inherited, k) end),
      do: invalid(node, "extension redefines an attribute")

    attrs = Map.merge(inherited, attrs)

    case {simple?, base} do
      {true, _} ->
        {nil, attrs, Wildcard.union(Map.get(base, :wildcard), wildcard, node), false}

      {false, %{kind: :complex, simple: nil}} ->
        if base.mixed != mixed and base.model != nil and (model != nil or mixed),
          do: invalid(node, "extension changes content kind")

        mixed = if model == nil, do: base.mixed, else: mixed

        {Model.combine(base.model, model, node), attrs,
         Wildcard.union(base.wildcard, wildcard, node), mixed}

      {false, %{kind: :any}} when is_nil(model) ->
        any = %{kind: :wildcard, namespace: :any, process: :lax, path: node.path}

        {Model.group("sequence", [Model.leaf(any, 0, :unbounded)], 1, 1, node), attrs,
         Wildcard.union(any, wildcard, node), true}

      _ ->
        invalid(node, "extension has an incompatible base")
    end
  end

  defp complex(node, model, attrs, wildcard, mixed, text, env) do
    model = if mixed and is_nil(model), do: Model.group("sequence", [], 1, 1, node), else: model
    cost = map_size(attrs) + Wildcard.size(wildcard) + if(model, do: model.size, else: 0)
    env = charge(env, node, cost)
    id_count = Enum.count(attrs, fn {_, a} -> a.use != "prohibited" and IDs.id?(a.type) end)
    if id_count > 1, do: invalid(node, "only one ID attribute is allowed")
    if env.groups, do: Model.check(model, env.registry, node)

    {%{
       kind: :complex,
       model: model,
       attrs: attrs,
       has_id: id_count == 1,
       wildcard: wildcard,
       mixed: mixed,
       simple: text,
       ancestors: [{{@xsd, "anyType"}, "restriction"}],
       depth: 0
     }, env}
  end

  defp parts(node, children, env, allow_model) do
    {model, rest, env} =
      case children do
        [%{tag: tag} = child | rest] when allow_model and (tag in @groups or tag == "group") ->
          {model, env} =
            if tag == "group",
              do: group_ref(child, env, false, :content),
              else: group(child, env, :content)

          empty = model.max == 0 or (model.members == [] and model.nullable)
          {if(empty, do: nil, else: model), rest, env}

        _ ->
          {nil, children, env}
      end

    {attrs, wildcard, env} = attributes(node, rest, env)
    {model, attrs, wildcard, env}
  end

  defp attributes(node, children, env) do
    {items, tail} = Enum.split_while(children, &(&1.tag in ["attribute", "attributeGroup"]))

    local =
      case tail do
        [] -> nil
        [%{tag: "anyAttribute"} = any] -> Wildcard.compile(any, node.context.target)
        [child | _] -> Node.unsupported(child)
      end

    Enum.reduce(items, {%{}, local, env}, fn
      %{tag: "attribute"} = child, {attrs, wildcard, env} ->
        {attr, env} = attribute(child, env, false)
        if Map.has_key?(attrs, attr.name), do: invalid(child, "duplicate attribute declaration")
        {Map.put(attrs, attr.name, attr), wildcard, env}

      child, {attrs, wildcard, env} ->
        Node.allow(child, ["ref"])
        Node.empty(child)
        name = Node.qname(child, Node.get!(child, "ref"))
        {group, env} = lookup({:attribute_group, name}, child, env)
        env = charge(env, child, map_size(group.attrs) + Wildcard.size(group.wildcard) + 1)

        attrs =
          Map.merge(attrs, group.attrs, fn _, _, _ ->
            invalid(child, "duplicate attribute declaration")
          end)

        {attrs, Wildcard.intersect(wildcard, group.wildcard, child), env}
    end)
  end

  defp attribute_group(node, env) do
    Node.allow(node, ["name"])
    {attrs, wildcard, env} = attributes(node, Node.children(node), charge(env, node))
    # A prohibition can remove a use in a direct restriction. It does
    # not contribute an attribute use to a referenced group (§3.6.2).
    uses = Map.reject(attrs, fn {_, attr} -> attr.use == "prohibited" end)
    {%{attrs: uses, wildcard: wildcard}, env}
  end

  defp named_group(node, env) do
    Node.allow(node, ["name"])

    case Node.children(node) do
      [%{tag: tag} = content] when tag in @groups ->
        Node.allow(content, [])
        {model, env} = group(content, env, :template)
        if env.groups, do: Model.check(model, env.registry, node)
        {model, charge(env, node, model.size)}

      _ ->
        invalid(node, "expected a model group")
    end
  end

  defp group_ref(node, env, nested?, context) do
    Node.allow(node, ["ref" | @occurs])
    Node.empty(node)
    {min, max} = bounds(node)
    name = Node.qname(node, Node.get!(node, "ref"))
    {model, env} = lookup({:group, name}, node, env)

    if model.kind == "all" and (nested? or max != 1),
      do: invalid(node, "invalid xs:all group reference")

    env = charge(env, node, model.size)
    {Model.reference(model, min, max, node, context), env}
  end

  defp group(node, env, context) do
    Node.allow(node, @occurs)
    {min, max} = bounds(node)
    all? = node.tag == "all"
    if all? and max != 1, do: invalid(node, "xs:all must have maxOccurs=1")

    {members, env} =
      Enum.map_reduce(Node.children(node), env, fn
        %{tag: "group"} = child, env when not all? ->
          group_ref(child, env, true, context)

        %{tag: "any"} = child, env when not all? ->
          {lo, hi} = bounds(child)
          {Model.leaf(Wildcard.compile(child, child.context.target), lo, hi), env}

        %{tag: "element"} = child, env ->
          {lo, hi} = bounds(child)
          if all? and hi not in [0, 1], do: invalid(child, "xs:all elements cannot repeat")

          {decl, env} =
            if child.attrs["ref"] do
              Node.allow(child, ["ref" | @occurs])
              Node.empty(child)
              name = Node.qname(child, child.attrs["ref"])
              fetch(env, {:element, name}, child)
              members = Map.get(env.groups || %{}, name, %{})

              decl = %{
                name: name,
                ref: true,
                path: child.path,
                substitutes: members,
                identity: env.element_types[name]
              }

              {decl, charge(env, child, map_size(members))}
            else
              element(child, env, false)
            end

          {Model.leaf(decl, lo, hi), env}

        %{tag: tag} = child, env when tag in ["sequence", "choice"] and not all? ->
          group(child, env, context)

        child, _ ->
          Node.unsupported(child)
      end)

    {Model.group(node.tag, members, min, max, node, context), env}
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

      {:ok, {:decimal, 1, digits, ""}} when byte_size(digits) <= 64 ->
        String.to_integer(digits)

      {:ok, {:decimal, 1, _, _}} ->
        Node.fail(node, :limit_exceeded, "occurrence bound exceeds 64 digits")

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
