defmodule Formata.XML.XSLT.Compiler do
  @moduledoc false

  alias Formata.XML.{CDATA, XSLT}
  alias Formata.XML.XPath.Numbers

  alias Formata.XML.XSLT.{
    AttributeSets,
    DecimalFormat,
    Encoding,
    Expression,
    Modules,
    NamespaceAlias,
    Number,
    XMLOutput
  }

  import Formata.XML.XSLT, only: [fail: 2, fail: 3]

  @bindings ["variable", "param"]

  def compile(doc, opts, read_source) do
    ctx = %{
      allow_raw: opts.allow_disable_output_escaping,
      scope: %{},
      globals: MapSet.new(),
      locals: MapSet.new(),
      named: MapSet.new()
    }

    {groups, base_uri, documents} = Modules.expand(doc, opts, read_source)

    {named, globals} =
      Enum.reduce(groups, {MapSet.new(), MapSet.new()}, fn {_, _, nodes}, {names, vars} ->
        local_names =
          keys(nodes, fn n -> n.tag == "template" and Map.has_key?(n.attrs, "name") end)

        local_vars = keys(nodes, &(&1.tag in @bindings))
        {MapSet.union(names, local_names), MapSet.union(vars, local_vars)}
      end)

    top = Enum.flat_map(groups, &elem(&1, 2))

    ctx =
      Map.merge(ctx, %{
        named: named,
        globals: globals,
        aliases: NamespaceAlias.compile(groups),
        attribute_sets: AttributeSets.names(top)
      })

    base = %{
      compatibility: opts.compatibility,
      allow_disable_output_escaping: opts.allow_disable_output_escaping,
      namespace_nodes: false,
      base_uri: base_uri,
      documents: false,
      templates: %{},
      patterns: [],
      globals: %{},
      output: %{},
      whitespace: [],
      keys: [],
      decimal_formats: DecimalFormat.compile(top),
      attribute_sets: AttributeSets.compile(top, ctx, &body/2)
    }

    program =
      Enum.reduce(groups, base, fn {rank, first, nodes}, program ->
        scope = Map.merge(ctx, %{rank: rank, first: first})
        Enum.reduce(nodes, program, &top_level(&1, scope, &2))
      end)

    output = program.output

    unless output["version"] in [nil, "1.0"] or
             (output["method"] in ["html", "text"] and
                output["version"] in ["4.0", "4.01", "5.0"]),
           do: unsupported("expected XML 1.0, HTML or text")

    %{
      program
      | output: Encoding.normalize(output, opts.compatibility),
        namespace_nodes: program.namespace_nodes or declarations_need?(program, :namespace),
        documents:
          if(program.documents or declarations_need?(program, :document),
            do: documents,
            else: %{}
          ),
        globals: order(program.globals),
        patterns: Enum.sort_by(program.patterns, &elem(&1, 0), :desc)
    }
  end

  defp keys(nodes, filter) do
    Enum.reduce(Enum.filter(nodes, filter), MapSet.new(), fn node, seen ->
      key = key(node, "name")
      if MapSet.member?(seen, key), do: invalid("duplicate global variable or named template")
      MapSet.put(seen, key)
    end)
  end

  defp top_level(%{tag: tag}, _, p) when tag in ~w(attribute-set decimal-format namespace-alias),
    do: p

  defp top_level(%{tag: "key"} = node, ctx, p) do
    allow(node, ~w(name match use))
    empty(node)

    ctx =
      Map.merge(ctx, %{
        scope: node.scope,
        origin: node.origin,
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
      ~w(method version encoding omit-xml-declaration standalone indent media-type doctype-public doctype-system cdata-section-elements)
    )

    empty(node)
    a = node.attrs

    unless a["method"] in [nil, "xml", "html", "text"],
      do: unsupported("expected XML, HTML or text")

    for k <- ["standalone", "omit-xml-declaration", "indent"],
        a[k] not in [nil, "yes", "no"],
        do: invalid("expected yes or no for #{k}")

    %{p | output: XMLOutput.merge(p.output, a, node.scope)}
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
        for {path, default} <- Expression.patterns(match, at_node(ctx, node)),
            do: {{ctx.rank, priority || default}, mode, path, {ctx.first, template}}
      else
        []
      end

    # Inspect the template once, even for a pattern with many union branches.
    %{
      p
      | templates: templates,
        patterns: patterns ++ p.patterns,
        namespace_nodes: p.namespace_nodes or template_needs?(template, patterns, :namespace),
        documents: p.documents or template_needs?(template, patterns, :document)
    }
  end

  defp top_level(node, _, _), do: unsupported("unsupported top-level declaration #{node.tag}")

  # Only keep original stylesheet trees for programs that can use document().
  # Namespace nodes are observable via the namespace axis and copies.
  # Compiled children live in lists and tuples, never scope maps.
  defp declarations_need?(program, feature) do
    needs?(program.keys, feature) or
      Enum.any?(program.globals, fn {_, value} -> needs?(value, feature) end) or
      Enum.any?(program.attribute_sets, fn {_, value} -> needs?(value, feature) end)
  end

  defp template_needs?(template, patterns, feature) do
    needs?(template, feature) or
      Enum.any?(patterns, fn {_, _, query, _} -> needs?(query, feature) end)
  end

  defp needs?({:document, _, _}, :document), do: true
  defp needs?({:namespace, _, _}, :namespace), do: true
  defp needs?({op, _}, :namespace) when op in [:copy, :copy_of], do: true
  defp needs?(node, feature) when is_tuple(node), do: needs?(Tuple.to_list(node), feature)
  defp needs?(nodes, feature) when is_list(nodes), do: Enum.any?(nodes, &needs?(&1, feature))
  defp needs?(_, _), do: false

  defp at_node(ctx, node), do: Map.merge(ctx, %{scope: node.scope, origin: node.origin})

  defp body(nodes, ctx) do
    {instructions, _} =
      Enum.map_reduce(nodes, ctx, fn
        text, ctx when is_binary(text) ->
          {text, ctx}

        %{tag: "variable"} = node, ctx ->
          {name, value} = binding(node, ctx)
          {{:bind, name, value}, local(ctx, name)}

        node, ctx ->
          {instruction(node, at_node(ctx, node)), ctx}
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
    ctx = at_node(ctx, node)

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

  defp instruction(%{tag: :unavailable} = node, ctx) do
    branches =
      for fallback <- node.children do
        allow(fallback, [])
        body(fallback.children, ctx)
      end

    {:fallback, node.name, branches}
  end

  defp instruction(%{tag: "fallback"}, _), do: :noop

  defp instruction(%{tag: "message"} = node, ctx) do
    allow(node, ~w(terminate))

    unless node.attrs["terminate"] in [nil, "yes", "no"],
      do: invalid("expected terminate=yes or no")

    {:message, node.attrs["terminate"] == "yes", body(node.children, ctx)}
  end

  defp instruction(%{tag: "apply-imports"} = node, _) do
    allow(node, [])
    empty(node)
    :apply_imports
  end

  defp instruction(%{tag: "number"} = node, ctx), do: {:number, Number.compile(node, ctx)}

  defp instruction(%{tag: :literal} = node, ctx) do
    node = NamespaceAlias.apply(node, ctx.aliases)
    attrs = for {name, value} <- node.literal, do: {name, Expression.avt(value, ctx)}
    {:literal, node.name, node.ns, AttributeSets.uses(node, ctx), attrs, body(node.children, ctx)}
  end

  defp instruction(%{tag: "text"} = node, ctx) do
    raw = raw?(node, [], ctx)
    unless Enum.all?(node.children, &is_binary/1), do: invalid("xsl:text requires character data")
    text = IO.iodata_to_binary(node.children)
    if raw, do: {:raw, text}, else: text
  end

  defp instruction(%{tag: "value-of"} = node, ctx) do
    raw = raw?(node, ["select"], ctx)
    empty(node)
    {if(raw, do: :raw_value, else: :value), expr(node, "select", ctx)}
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
        allow(n, ~w(select data-type order case-order lang))
        empty(n)
        local = at_node(ctx, n)

        options =
          for key <- ~w(data-type order case-order lang) do
            if value = n.attrs[key], do: Expression.avt(value, local)
          end

        {Expression.parse(n.attrs["select"] || ".", local), options}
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

  defp allow(%{forward: true}, _), do: :ok

  defp allow(node, names) do
    for key <- Map.keys(node.attrs),
        key not in names,
        do: unsupported("unsupported attribute #{key} on xsl:#{node.tag}")
  end

  defp raw?(node, attrs, ctx) do
    allow(node, ["disable-output-escaping" | attrs])

    case node.attrs["disable-output-escaping"] do
      v when v in [nil, "no"] -> false
      "yes" when ctx.allow_raw -> true
      "yes" -> unsupported("disable-output-escaping requires explicit opt-in")
      _ -> invalid("expected yes or no for disable-output-escaping")
    end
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
  defp expr(node, key, ctx), do: Expression.parse(required(node, key), at_node(ctx, node))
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
