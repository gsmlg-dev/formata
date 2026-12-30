defmodule Formata.XML.XSLT.Compiler do
  @moduledoc false

  alias Formata.XML.{CDATA, Element, Namespaces, XSLT}
  alias Formata.XML.XPath.Numbers
  alias Formata.XML.XSLT.{AttributeSets, Expression, Modules, Number}
  import Formata.XML.XSLT, only: [fail: 2, fail: 3]

  @xsl "http://www.w3.org/1999/XSL/Transform"
  @xml "http://www.w3.org/XML/1998/namespace"
  @bindings ["variable", "param"]

  def compile(root, opts, read_source) do
    ctx = %{
      scope: Namespaces.initial(),
      preserve: false,
      excluded: MapSet.new([@xsl, @xml]),
      output_ns: %{},
      globals: MapSet.new(),
      locals: MapSet.new(),
      named: MapSet.new()
    }

    groups =
      Modules.expand(sheet(root, ctx), opts, fn input, remaining ->
        {root, size} = read_source.(input, remaining)
        {sheet(root, ctx), size}
      end)

    {named, globals} =
      Enum.reduce(groups, {MapSet.new(), MapSet.new()}, fn {_, _, nodes}, {names, vars} ->
        local_names =
          keys(nodes, fn n -> n.tag == "template" and Map.has_key?(n.attrs, "name") end)

        local_vars = keys(nodes, &(&1.tag in @bindings))
        {MapSet.union(names, local_names), MapSet.union(vars, local_vars)}
      end)

    top = Enum.flat_map(groups, &elem(&1, 2))

    ctx =
      Map.merge(ctx, %{named: named, globals: globals, attribute_sets: AttributeSets.names(top)})

    base = %{
      namespace_nodes: false,
      templates: %{},
      patterns: [],
      globals: %{},
      output: %{},
      whitespace: [],
      keys: [],
      attribute_sets: AttributeSets.compile(top, ctx, &body/2)
    }

    program =
      Enum.reduce(groups, base, fn {rank, first, nodes}, program ->
        scope = Map.merge(ctx, %{rank: rank, first: first})
        Enum.reduce(nodes, program, &top_level(&1, scope, &2))
      end)

    output = program.output

    if output["method"] not in ["html", "text"] and
         (output["version"] not in [nil, "1.0"] or output["indent"] == "yes" or
            Map.has_key?(output, "doctype-public") or Map.has_key?(output, "doctype-system")),
       do: unsupported("XML output requires unindented XML 1.0 without a doctype")

    %{
      program
      | namespace_nodes:
          program.namespace_nodes or
            needs_namespaces?(program.keys) or
            Enum.any?(program.globals, fn {_, value} -> needs_namespaces?(value) end) or
            Enum.any?(program.attribute_sets, fn {_, value} -> needs_namespaces?(value) end),
        globals: order(program.globals),
        patterns: Enum.sort_by(program.patterns, &elem(&1, 0), :desc)
    }
  end

  defp sheet(root, ctx) do
    sheet = read(root, ctx)

    if sheet.tag not in ["stylesheet", "transform"],
      do: invalid("expected xsl:stylesheet or xsl:transform")

    allow(sheet, ~w(version exclude-result-prefixes))
    if required(sheet, "version") != "1.0", do: unsupported("only XSLT 1.0 is supported")
    declarations(sheet)
  end

  defp keys(nodes, filter) do
    Enum.reduce(Enum.filter(nodes, filter), MapSet.new(), fn node, seen ->
      key = key(node, "name")
      if MapSet.member?(seen, key), do: invalid("duplicate global variable or named template")
      MapSet.put(seen, key)
    end)
  end

  defp top_level(%{tag: "attribute-set"}, _, p), do: p

  defp top_level(%{tag: "key"} = node, ctx, p) do
    allow(node, ~w(name match use))
    empty(node)

    ctx =
      Map.merge(ctx, %{
        scope: node.scope,
        globals: MapSet.new(),
        locals: MapSet.new(),
        defining_key: true
      })

    patterns = Expression.patterns(required(node, "match"), ctx)
    use_expr = expr(node, "use", ctx)
    %{p | keys: [{key(node, "name"), patterns, use_expr} | p.keys]}
  end

  defp top_level(%{tag: "output"} = node, _, p) do
    allow(
      node,
      ~w(method version encoding omit-xml-declaration standalone indent media-type doctype-public doctype-system)
    )

    empty(node)
    a = node.attrs

    unless a["method"] in [nil, "xml", "html", "text"] and
             a["version"] in [nil, "1.0", "4.0", "4.01", "5.0"] and
             String.upcase(a["encoding"] || "UTF-8", :ascii) == "UTF-8",
           do: unsupported("expected XML, HTML or text in UTF-8")

    for k <- ["standalone", "omit-xml-declaration", "indent"],
        a[k] not in [nil, "yes", "no"],
        do: invalid("expected yes or no for #{k}")

    %{p | output: Map.merge(p.output, a)}
  end

  defp top_level(%{tag: instr} = node, ctx, p) when instr in ["strip-space", "preserve-space"] do
    allow(node, ["elements"])
    empty(node)

    rules =
      for token <- split(required(node, "elements")) do
        test =
          case token do
            "*" ->
              :any

            _ ->
              case :binary.split(token, ":") do
                [prefix, "*"] -> {elem(Expression.key(prefix <> ":a", node.scope), 0), :any}
                _ -> Expression.key(token, node.scope)
              end
          end

        {test, {ctx.rank, instr == "strip-space"}}
      end

    if rules == [], do: invalid("expected a nonempty list of names")
    %{p | whitespace: rules ++ p.whitespace}
  end

  defp top_level(%{tag: tag} = node, ctx, p) when tag in @bindings do
    {name, val} = binding(node, ctx)
    %{p | globals: Map.put(p.globals, name, {tag, val})}
  end

  defp top_level(%{tag: "template"} = node, ctx, p) do
    allow(node, ~w(match name mode priority))
    name = optional_key(node, "name")
    mode = optional_key(node, "mode")
    match = node.attrs["match"]

    if match == nil and (name == nil or mode != nil or node.attrs["priority"] != nil),
      do: invalid("template requires a match pattern or a name")

    {params, rest} = Enum.split_while(node.children, &tag?(&1, "param"))

    {params, ctx} =
      Enum.map_reduce(params, ctx, fn param, ctx ->
        {key, _} = decl = binding(param, ctx)
        {decl, local(ctx, key)}
      end)

    template = {params, body(rest, ctx)}
    templates = if name, do: Map.put(p.templates, name, template), else: p.templates

    priority =
      if value = node.attrs["priority"] do
        priority = Numbers.parse(value)
        unless is_float(priority), do: invalid("invalid template priority")
        priority
      end

    patterns =
      if match do
        for {path, default} <- Expression.patterns(match, %{ctx | scope: node.scope}),
            do: {{ctx.rank, priority || default}, mode, path, {ctx.first, template}}
      else
        []
      end

    # Inspect the template once, even for a pattern with many union branches.
    namespace_nodes =
      p.namespace_nodes or needs_namespaces?(template) or
        Enum.any?(patterns, fn {_, _, query, _} -> needs_namespaces?(query) end)

    %{
      p
      | templates: templates,
        patterns: patterns ++ p.patterns,
        namespace_nodes: namespace_nodes
    }
  end

  defp top_level(node, _, _), do: unsupported("unsupported top-level declaration #{node.tag}")

  # Namespace nodes are observable via the namespace axis and copies.
  # Prefix resolution itself only needs expanded names. Compiled expression
  # and instruction children live in lists and tuples, never scope maps.
  defp needs_namespaces?({:namespace, _, _}), do: true
  defp needs_namespaces?({op, _}) when op in [:copy, :copy_of], do: true
  defp needs_namespaces?(node) when is_tuple(node), do: needs_namespaces?(Tuple.to_list(node))
  defp needs_namespaces?(nodes) when is_list(nodes), do: Enum.any?(nodes, &needs_namespaces?/1)
  defp needs_namespaces?(_), do: false

  defp body(nodes, ctx) do
    {instructions, _} =
      Enum.map_reduce(nodes, ctx, fn
        text, ctx when is_binary(text) ->
          {text, ctx}

        %{tag: "variable"} = node, ctx ->
          {name, value} = binding(node, ctx)
          {{:bind, name, value}, local(ctx, name)}

        node, ctx ->
          {instruction(node, %{ctx | scope: node.scope}), ctx}
      end)

    instructions
  end

  defp local(ctx, name) do
    if MapSet.member?(ctx.locals, name),
      do: fail(:invalid_stylesheet, "duplicate local variable", %{name: name})

    %{ctx | locals: MapSet.put(ctx.locals, name)}
  end

  defp binding(node, ctx) do
    allow(node, ~w(name select))
    ctx = %{ctx | scope: node.scope}

    value =
      cond do
        node.attrs["select"] != nil ->
          empty(node)
          {:select, expr(node, "select", ctx)}

        node.children == [] ->
          {:select, ""}

        true ->
          {:body, body(node.children, ctx)}
      end

    {key(node, "name"), value}
  end

  defp instruction(%{tag: "apply-imports"} = node, _) do
    allow(node, [])
    empty(node)
    :apply_imports
  end

  defp instruction(%{tag: "number"} = node, ctx), do: {:number, Number.compile(node, ctx)}

  defp instruction(%{tag: :literal} = node, ctx) do
    attrs = for {name, value} <- node.literal, do: {name, Expression.avt(value, ctx)}
    {:literal, node.name, node.ns, AttributeSets.uses(node, ctx), attrs, body(node.children, ctx)}
  end

  defp instruction(%{tag: "text"} = node, _) do
    escaping(node, [])
    unless Enum.all?(node.children, &is_binary/1), do: invalid("xsl:text requires character data")
    IO.iodata_to_binary(node.children)
  end

  defp instruction(%{tag: "value-of"} = node, ctx) do
    escaping(node, ["select"])
    empty(node)
    {:value, expr(node, "select", ctx)}
  end

  defp instruction(%{tag: "copy-of"} = node, ctx) do
    allow(node, ["select"])
    empty(node)
    {:copy_of, expr(node, "select", ctx)}
  end

  defp instruction(%{tag: "copy"} = node, ctx) do
    allow(node, ["use-attribute-sets"])
    {:copy, {AttributeSets.uses(node, ctx), body(node.children, ctx)}}
  end

  defp instruction(%{tag: "if"} = node, ctx) do
    allow(node, ["test"])
    {:choose, [{expr(node, "test", ctx), body(node.children, ctx)}]}
  end

  defp instruction(%{tag: "choose"} = node, ctx) do
    allow(node, [])
    {cases, rest} = Enum.split_while(declarations(node), &tag?(&1, "when"))
    if cases == [], do: invalid("xsl:choose requires xsl:when")

    branches =
      Enum.map(cases, fn n ->
        allow(n, ["test"])
        {expr(n, "test", ctx), body(n.children, ctx)}
      end)

    fallback =
      case rest do
        [] ->
          []

        [%{tag: "otherwise"} = n] ->
          allow(n, [])
          [{true, body(n.children, ctx)}]

        _ ->
          invalid("unexpected instruction in xsl:choose")
      end

    {:choose, branches ++ fallback}
  end

  defp instruction(%{tag: "for-each"} = node, ctx) do
    allow(node, ["select"])
    {sort, rest} = sorts(node.children, ctx)
    {:each, expr(node, "select", ctx), sort, body(rest, ctx)}
  end

  defp instruction(%{tag: "apply-templates"} = node, ctx) do
    allow(node, ~w(select mode))
    select = Expression.parse(node.attrs["select"] || "node()", ctx)
    {sort, rest} = sorts(declarations(node), ctx)
    {:apply, select, sort, optional_key(node, "mode"), arguments(rest, ctx)}
  end

  defp instruction(%{tag: "call-template"} = node, ctx) do
    allow(node, ["name"])
    name = key(node, "name")
    unless MapSet.member?(ctx.named, name), do: invalid("unknown named template")
    {:call, name, arguments(declarations(node), ctx)}
  end

  defp instruction(%{tag: tag} = node, ctx) when tag in ["element", "attribute"] do
    allow(
      node,
      if(tag == "element", do: ~w(name namespace use-attribute-sets), else: ~w(name namespace))
    )

    kind = if tag == "element", do: :element, else: :attribute
    name = Expression.avt(required(node, "name"), ctx)
    ns = if uri = node.attrs["namespace"], do: Expression.avt(uri, ctx)
    uses = if kind == :element, do: AttributeSets.uses(node, ctx), else: []
    {:dynamic, kind, name, ns, node.scope, uses, body(node.children, ctx)}
  end

  defp instruction(%{tag: "comment"} = node, ctx) do
    allow(node, [])
    {:comment, body(node.children, ctx)}
  end

  defp instruction(%{tag: "processing-instruction"} = node, ctx) do
    allow(node, ["name"])
    {:pi, Expression.avt(required(node, "name"), ctx), body(node.children, ctx)}
  end

  defp instruction(node, _), do: unsupported("unsupported or misplaced xsl:#{node.tag}")

  defp sorts(nodes, ctx) do
    {items, rest} = Enum.split_while(nodes, &tag?(&1, "sort"))

    if length(items) > 32, do: fail(:limit_exceeded, "XSLT allows at most 32 sort keys")

    keys =
      for n <- items do
        allow(n, ~w(select data-type order))
        empty(n)
        type = n.attrs["data-type"] || "text"
        order = n.attrs["order"] || "ascending"

        unless type in ["number", "text"] and order in ["ascending", "descending"],
          do: unsupported("unsupported sort options")

        {Expression.parse(n.attrs["select"] || ".", %{ctx | scope: n.scope}), type, order}
      end

    {keys, rest}
  end

  defp arguments(nodes, ctx) do
    params =
      for node <- nodes do
        unless tag?(node, "with-param"), do: invalid("expected xsl:with-param")
        binding(node, ctx)
      end

    if map_size(Map.new(params)) != length(params), do: invalid("duplicate xsl:with-param")
    params
  end

  # Bind global variables in dependency order so references can point
  # forwards. Detect cycles even for bindings unused by the entry template.
  defp order(bindings) do
    {rev, _} =
      Enum.reduce(Map.keys(bindings), {[], MapSet.new()}, &visit(&1, bindings, MapSet.new(), &2))

    Enum.reverse(rev)
  end

  defp visit(key, all, stack, {_, done} = acc) do
    cond do
      MapSet.member?(done, key) ->
        acc

      MapSet.member?(stack, key) ->
        fail(:variable_cycle, "circular stylesheet variable")

      true ->
        {tag, value} = Map.fetch!(all, key)
        refs = refs(value, MapSet.new())
        stack = MapSet.put(stack, key)

        {rev, done} =
          Enum.reduce(refs, acc, fn name, acc ->
            if Map.has_key?(all, name), do: visit(name, all, stack, acc), else: acc
          end)

        {[{key, tag, value} | rev], MapSet.put(done, key)}
    end
  end

  defp refs({:var, key}, acc), do: MapSet.put(acc, key)
  defp refs(tuple, acc) when is_tuple(tuple), do: refs(Tuple.to_list(tuple), acc)

  defp refs([{:bind, key, value} | tail], acc) do
    # A local declaration hides the global only for later siblings.
    following = refs(tail, MapSet.new()) |> MapSet.delete(key)
    MapSet.union(following, refs(value, acc))
  end

  defp refs([head | tail], acc), do: refs(tail, refs(head, acc))
  defp refs(_, acc), do: acc

  defp read(%Element{} = el, ctx) do
    scope = Map.merge(ctx.scope, el.namespaces)
    scope = if scope[nil] == "", do: Map.delete(scope, nil), else: scope
    tag = if el.name.uri == @xsl, do: el.name.local, else: :literal

    preserve =
      case Formata.XML.attribute(el, {@xml, "space"}) do
        "preserve" -> true
        "default" -> false
        nil -> ctx.preserve
        _ -> invalid("invalid xml:space")
      end

    excluded =
      case tag do
        :literal ->
          Formata.XML.attribute(el, {@xsl, "exclude-result-prefixes"})

        t when t in ["stylesheet", "transform"] ->
          Formata.XML.attribute(el, "exclude-result-prefixes")

        _ ->
          nil
      end

    excluded =
      Enum.reduce(split(excluded || ""), ctx.excluded, fn p, set ->
        prefix = if p != "#default", do: p
        uri = scope[prefix] || invalid("unbound excluded prefix")
        MapSet.put(set, uri)
      end)

    output_ns =
      if map_size(el.namespaces) == 0 and excluded == ctx.excluded do
        ctx.output_ns
      else
        Map.reject(scope, fn {_, uri} -> MapSet.member?(excluded, uri) end)
      end

    ctx = %{ctx | scope: scope, preserve: preserve, excluded: excluded, output_ns: output_ns}

    children =
      Enum.flat_map(coalesce(el.children), fn
        %Element{} = child ->
          [read(child, ctx)]

        s when is_binary(s) ->
          if tag == "text" or preserve or not whitespace?(s), do: [s], else: []

        _ ->
          []
      end)

    if tag == :literal do
      literal =
        Enum.flat_map(el.attributes, fn a ->
          cond do
            a.name.uri != @xsl -> [{a.name, a.value}]
            a.name.local in ["exclude-result-prefixes", "use-attribute-sets"] -> []
            true -> unsupported("unsupported xsl:#{a.name.local} on literal element")
          end
        end)

      %{
        tag: tag,
        scope: scope,
        children: children,
        literal: literal,
        uses: Formata.XML.attribute(el, {@xsl, "use-attribute-sets"}),
        name: el.name,
        ns: if(el.namespaces[nil] == "", do: Map.put(output_ns, nil, ""), else: output_ns)
      }
    else
      attrs =
        Enum.reduce(el.attributes, %{}, fn a, acc ->
          case a.name.uri do
            nil -> Map.put(acc, a.name.local, a.value)
            @xml -> acc
            _ -> unsupported("unsupported namespaced instruction attribute")
          end
        end)

      %{tag: tag, scope: scope, children: children, attrs: attrs}
    end
  end

  defp allow(node, names) do
    for key <- Map.keys(node.attrs),
        key not in names,
        do: unsupported("unsupported attribute #{key} on xsl:#{node.tag}")
  end

  defp escaping(node, attrs) do
    allow(node, ["disable-output-escaping" | attrs])

    if node.attrs["disable-output-escaping"] not in [nil, "no"],
      do: unsupported("disabling output escaping is unsupported")
  end

  defp empty(node), do: if(node.children != [], do: invalid("expected empty xsl:#{node.tag}"))

  defp declarations(node) do
    if Enum.any?(node.children, &is_binary/1),
      do: invalid("unexpected text inside xsl:#{node.tag}")

    node.children
  end

  defp tag?(%{tag: tag}, tag), do: true
  defp tag?(_, _), do: false

  defp required(node, key),
    do: Map.get_lazy(node.attrs, key, fn -> invalid("missing #{key} on xsl:#{node.tag}") end)

  defp key(node, key), do: Expression.key(required(node, key), node.scope)
  defp optional_key(node, key), do: if(Map.has_key?(node.attrs, key), do: key(node, key))
  defp expr(node, key, ctx), do: Expression.parse(required(node, key), %{ctx | scope: node.scope})
  defp invalid(message), do: XSLT.fail(:invalid_stylesheet, message)
  defp unsupported(message), do: XSLT.fail(:unsupported_feature, message)
  defp split(value), do: String.split(value, [" ", "\r", "\n", "\t"], trim: true)
  # A CDATA boundary does not separate XPath text nodes. Whitespace
  # stripping applies to the whole logical text node on both sides.
  def coalesce(items), do: coalesce(items, [], [])
  defp coalesce([%CDATA{value: text} | rest], run, acc), do: coalesce(rest, [text | run], acc)
  defp coalesce([s | rest], run, acc) when is_binary(s), do: coalesce(rest, [s | run], acc)
  defp coalesce([item | rest], run, acc), do: coalesce(rest, [], [item | join(run, acc)])
  defp coalesce([], run, acc), do: Enum.reverse(join(run, acc))
  defp join([], acc), do: acc
  defp join([s], acc), do: [s | acc]
  defp join(run, acc), do: [IO.iodata_to_binary(Enum.reverse(run)) | acc]

  def whitespace?(""), do: true
  def whitespace?(<<c, rest::binary>>) when c in [9, 10, 13, 32], do: whitespace?(rest)
  def whitespace?(_), do: false
end
