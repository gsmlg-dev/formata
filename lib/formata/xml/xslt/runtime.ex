defmodule Formata.XML.XSLT.Runtime do
  @moduledoc false

  alias Formata.XML.{Attribute, Comment, Document, Element, ProcessingInstruction, XSLT}
  alias Formata.XML.XPath.{Budget, Evaluator, Index, Namespace, Values}

  alias Formata.XML.XSLT.{
    AttributeSets,
    Compiler,
    DecimalFormat,
    Expression,
    Functions,
    Keys,
    Number,
    Result
  }

  # Keep the XPath index, dynamic context and remaining allowance for the
  # entire transformation. A nested call never gets a fresh operation limit.
  def transform(doc, program, config, xml) do
    state =
      Budget.new(%{
        max_operations: config.max_operations,
        max_nodes: config.max_index_nodes,
        max_string_bytes: config.max_string_bytes,
        limits: Map.merge(xml, config),
        program: program,
        frame: Result.root(),
        built: 0,
        bytes: 0,
        temp_bytes: 0,
        temporary: false
      })

    state = if program.namespace_nodes, do: state, else: Map.put(state, :scope, nil)
    doc = strip(doc, program.whitespace)
    {index, 0, state} = Index.build(doc, state)

    ctx = %{
      index: index,
      id: 0,
      position: 1,
      size: 1,
      variables: %{},
      resolve_variable: &global/3,
      depth: 0,
      current_rule: nil,
      lookup_key: &Keys.lookup/4,
      format_number: &DecimalFormat.format/4,
      xslt_function: &Functions.call/5,
      mode: nil
    }

    state = Keys.build(program.keys, ctx, state)
    {dispatch, state} = rules(program.patterns, ctx, state)
    definitions = Map.new(program.globals, fn {key, tag, default} -> {key, {tag, default}} end)

    state =
      Map.merge(state, %{
        rules: dispatch,
        globals: %{},
        pending_globals: definitions,
        evaluating: MapSet.new()
      })

    # Direct references have already been ordered by the compiler. A
    # template invoked from a global can additionally read a later binding
    # via a runtime-selected rule. Resolve and cache it on first use.
    state =
      Enum.reduce(program.globals, state, fn {key, _, _}, s -> elem(global(key, ctx, s), 1) end)

    state = dispatch(%{ctx | variables: state.globals}, %{}, state)
    Result.children(state.frame)
  end

  defp global(key, ctx, state) do
    cond do
      is_map_key(state.globals, key) ->
        {Map.fetch!(state.globals, key), state}

      MapSet.member?(state.evaluating, key) ->
        XSLT.fail(:variable_cycle, "circular stylesheet variable", %{name: key})

      true ->
        {tag, default} = Map.fetch!(state.pending_globals, key)
        stack = state.evaluating
        state = Budget.charge(%{state | evaluating: MapSet.put(stack, key)})

        global_context = %{
          Map.delete(ctx, :current)
          | current_rule: nil,
            id: 0,
            position: 1,
            size: 1,
            mode: nil,
            variables: state.globals
        }

        {value, state} =
          case {tag, Map.fetch(state.limits.params, key)} do
            {"param", {:ok, provided}} -> {provided, state}
            _ -> binding_value(default, global_context, state)
          end

        {value, %{state | globals: Map.put(state.globals, key, value), evaluating: stack}}
    end
  end

  # Match once per pattern, including its predicates. Install higher
  # priority rules first, breaking ties in reverse declaration order.
  defp rules(patterns, ctx, state) do
    Enum.reduce(patterns, {%{}, state}, fn {{rank, _}, mode, query, {first, template}},
                                           {rules, state} ->
      {ids, state} = Evaluator.eval(query, ctx, state)
      state = Budget.charge(state, length(ids))
      entry = {first, rank, template}

      rules =
        Enum.reduce(ids, rules, fn id, acc ->
          Map.update(acc, {mode, id}, [entry], fn
            [{_, ^rank, _} | _] = entries -> entries
            entries -> [entry | entries]
          end)
        end)

      {rules, state}
    end)
  end

  defp dispatch(ctx, params, state) do
    dispatch(ctx, params, state, 0, :all)
  end

  defp dispatch(ctx, params, state, low, high) do
    entries = Map.get(state.rules, {ctx.mode, ctx.id}, [])
    state = Budget.charge(state, length(entries))

    case Enum.find(Enum.reverse(entries), fn {_, rank, _} ->
           rank >= low and (high == :all or rank < high)
         end) do
      {first, rank, template} ->
        invoke(template, %{ctx | current_rule: {first, rank}}, params, state)

      nil ->
        ctx = enter(%{ctx | current_rule: nil}, state)

        case Index.node_at(ctx.index, ctx.id) do
          node when is_struct(node, Document) or is_struct(node, Element) ->
            {ids, state} = Index.select(ctx.index, ctx.id, :child, :node, state)
            each(ids, ctx, state, &dispatch(&1, %{}, &2))

          %Attribute{value: value} ->
            Result.emit(state, value)

          text when is_binary(text) ->
            Result.emit(state, text)

          _ ->
            state
        end
    end
  end

  defp enter(ctx, state) do
    Result.limit(state, :max_template_depth, ctx.depth + 1)
    %{ctx | depth: ctx.depth + 1}
  end

  defp invoke({defaults, code}, ctx, params, state) do
    ctx = enter(%{ctx | variables: state.globals}, state)

    {ctx, state} =
      Enum.reduce(defaults, {ctx, state}, fn {key, default}, {ctx, state} ->
        {value, state} =
          case Map.fetch(params, key) do
            {:ok, value} -> {value, state}
            :error -> binding_value(default, ctx, state)
          end

        {bind(ctx, key, value), Budget.charge(state)}
      end)

    run(code, ctx, state)
  end

  defp bind(ctx, name, value), do: %{ctx | variables: Map.put(ctx.variables, name, value)}

  defp arguments(args, ctx, state) do
    Enum.reduce(args, {%{}, state}, fn {name, binding}, {map, state} ->
      {value, state} = binding_value(binding, ctx, state)
      {Map.put(map, name, value), Budget.charge(state)}
    end)
  end

  defp binding_value({:select, expr}, ctx, state), do: Evaluator.eval(expr, ctx, state)

  defp binding_value({:body, body}, ctx, state) do
    {nodes, state} = temporary(body, ctx, state)
    text = Formata.XML.text(%Element{name: %Formata.XML.Name{local: "fragment"}, children: nodes})
    {{:fragment, text, nodes}, Budget.string(state, text)}
  end

  defp temporary(body, ctx, state) do
    # Temporary trees have a separate cumulative allowance. Constructing
    # the text of an attribute must not debit its final output size twice.
    result = run(body, ctx, %{state | frame: Result.root(), temporary: true})
    {Result.children(result.frame), %{result | frame: state.frame, temporary: state.temporary}}
  end

  defp text(body, ctx, state) do
    {nodes, state} = temporary(body, ctx, state)

    if not Enum.all?(nodes, &is_binary/1),
      do: XSLT.fail(:invalid_result, "expected text-only construction")

    value = IO.iodata_to_binary(nodes)
    {value, Budget.string(state, value)}
  end

  defp run([], _, state), do: state

  defp run([{:bind, name, expr} | tail], ctx, state) do
    {value, state} = binding_value(expr, ctx, Budget.charge(state))
    run(tail, bind(ctx, name, value), state)
  end

  defp run([ins | tail], ctx, state), do: run(tail, ctx, execute(ins, ctx, Budget.charge(state)))

  defp deliver(handler, event) do
    handler.(event)
  rescue
    e -> XSLT.fail(:message_handler_failed, "xsl:message handler failed", %{reason: e.__struct__})
  catch
    :throw, _ -> XSLT.fail(:message_handler_failed, "xsl:message handler threw")
  end

  defp execute(:noop, _, state), do: state

  defp execute({:fallback, name, []}, _, _) do
    XSLT.fail(:unsupported_feature, "unavailable instruction without xsl:fallback", %{
      name: {name.uri, name.local}
    })
  end

  defp execute({:fallback, _, branches}, ctx, state) do
    Enum.reduce(branches, state, fn body, s -> run(body, ctx, Budget.charge(s)) end)
  end

  defp execute({:message, terminate, body}, ctx, state) do
    {{:fragment, text, _}, state} = binding_value({:body, body}, ctx, state)

    if handler = state.limits.on_message,
      do: deliver(handler, %{message: text, terminate: terminate})

    if terminate,
      do: XSLT.fail(:terminated, "xsl:message requested termination", %{message: text})

    state
  end

  defp execute(text, _, state) when is_binary(text), do: Result.emit(state, text)

  defp execute(:apply_imports, %{current_rule: nil}, _),
    do: XSLT.fail(:invalid_context, "apply-imports requires a current template rule")

  defp execute(:apply_imports, %{current_rule: {first, rank}} = ctx, state),
    do: dispatch(ctx, %{}, state, first, rank)

  defp execute({:number, spec}, ctx, state), do: Number.execute(spec, ctx, state, &avt/3)

  defp execute({:literal, name, ns, uses, attrs, body}, ctx, state) do
    parent = state.frame
    state = Result.open(state, name, ns)
    state = AttributeSets.emit(uses, ctx, state, &run/3)

    state =
      Enum.reduce(attrs, state, fn {name, parts}, state ->
        {value, state} = avt(parts, ctx, state)
        Result.attribute(state, name, value)
      end)

    Result.close(run(body, ctx, state), parent)
  end

  defp execute({:dynamic, kind, parts, ns, scope, uses, body}, ctx, state) do
    {raw, state} = avt(parts, ctx, state)
    {uri, state} = if ns, do: avt(ns, ctx, state), else: {nil, state}
    name = Expression.name(raw, kind, uri, scope)

    if kind == :element do
      parent = state.frame
      state = AttributeSets.emit(uses, ctx, Result.open(state, name, %{}), &run/3)
      Result.close(run(body, ctx, state), parent)
    else
      {value, state} = text(body, ctx, state)
      Result.attribute(state, name, value)
    end
  end

  defp execute({:comment, body}, ctx, state) do
    {value, state} = text(body, ctx, state)
    Result.emit(state, %Comment{value: value})
  end

  defp execute({:pi, name, body}, ctx, state) do
    {target, state} = avt(name, ctx, state)
    {value, state} = text(body, ctx, state)
    Result.emit(state, %ProcessingInstruction{target: target, data: value})
  end

  defp execute({:value, expr}, ctx, state) do
    {value, state} = Evaluator.eval({:call, "string", [expr]}, ctx, state)
    Result.emit(state, value)
  end

  defp execute({:copy_of, expr}, ctx, state) do
    {value, state} = Evaluator.eval(expr, ctx, state)

    case value do
      ids when is_list(ids) -> Enum.reduce(ids, state, fn id, s -> copy(id, :deep, ctx, s) end)
      {:fragment, _, nodes} -> Enum.reduce(nodes, state, &copy_result/2)
      scalar -> Result.emit(state, Values.string(scalar))
    end
  end

  defp execute({:copy, body}, ctx, state), do: copy(ctx.id, body, ctx, state)

  defp execute({:choose, branches}, ctx, state) do
    Enum.reduce_while(branches, state, fn {expr, body}, state ->
      {yes, state} = Evaluator.eval({:call, "boolean", [expr]}, ctx, state)
      if yes, do: {:halt, run(body, ctx, state)}, else: {:cont, state}
    end)
  end

  defp execute({:each, expr, sort, body}, ctx, state) do
    {ids, state} = selection(expr, sort, ctx, state)
    each(ids, %{ctx | current_rule: nil}, state, &run(body, &1, &2))
  end

  defp execute({:apply, expr, sort, mode, args}, ctx, state) do
    {ids, state} = selection(expr, sort, ctx, state)
    {params, state} = arguments(args, ctx, state)
    each(ids, %{ctx | mode: mode}, state, &dispatch(&1, params, &2))
  end

  defp execute({:call, name, args}, ctx, state) do
    {params, state} = arguments(args, ctx, state)
    invoke(state.program.templates[name], ctx, params, state)
  end

  defp avt(parts, ctx, state) do
    {rev, _, state} =
      Enum.reduce(parts, {[], 0, state}, fn part, {acc, n, state} ->
        {value, state} =
          case part do
            {:expr, expr} -> Evaluator.eval({:call, "string", [expr]}, ctx, state)
            text -> {text, Budget.string(state, text)}
          end

        n = n + byte_size(value)
        Budget.check(state, :max_string_bytes, n)
        {[value | acc], n, state}
      end)

    {IO.iodata_to_binary(Enum.reverse(rev)), state}
  end

  defp each(ids, ctx, state, fun) do
    size = length(ids)

    {_, state} =
      Enum.reduce(ids, {1, Budget.charge(state, size)}, fn id, {i, state} ->
        {i + 1, fun.(%{ctx | id: id, position: i, size: size}, state)}
      end)

    state
  end

  defp selection(expr, sort, ctx, state) do
    {ids, state} = Evaluator.eval(expr, ctx, state)
    unless is_list(ids), do: XSLT.fail(:invalid_type, "XSLT selection requires a node-set")
    sort(ids, sort, ctx, state)
  end

  defp sort(ids, [], _, state), do: {ids, state}

  defp sort(ids, sort, ctx, state) do
    # Options are AVTs in the caller's context. Only select runs once per row.
    {sort, state} =
      Enum.map_reduce(sort, state, fn {expr, options}, state ->
        {[type, order, first, lang], state} =
          Enum.map_reduce(options, state, fn
            nil, s -> {nil, s}
            parts, s -> avt(parts, ctx, s)
          end)

        unless type in [nil, "text", "number"] and order in [nil, "ascending", "descending"] and
                 first in [nil, "lower-first", "upper-first"],
               do: XSLT.fail(:unsupported_feature, "unsupported sort options")

        mode =
          cond do
            type == "number" -> :number
            first == "upper-first" -> :upper
            first == "lower-first" or lang != nil -> :lower
            true -> :text
          end

        {{expr, mode, order || "ascending"}, state}
      end)

    size = length(ids)
    state = Budget.charge(state, size * length(sort))

    {rows, state} =
      Enum.map_reduce(Enum.with_index(ids, 1), state, fn {id, i}, state ->
        ctx = %{ctx | id: id, size: size, position: i}

        {values, state} =
          Enum.map_reduce(sort, state, fn {expr, type, _}, state ->
            {text, state} = Evaluator.eval({:call, "string", [expr]}, ctx, state)
            # Sort keys are strings before numerical conversion, even when
            # the XPath expression returned a boolean or a number.
            sort_key(text, type, state)
          end)

        {{id, values}, state}
      end)

    rows = Enum.sort(rows, fn {_, a}, {_, b} -> before?(a, b, sort) end)
    {Enum.map(rows, &elem(&1, 0)), state}
  end

  defp sort_key(text, :number, state), do: {rank(Values.number(text)), state}
  defp sort_key(text, :text, state), do: {rank(text), state}

  # Unicode case mapping gives deterministic primary weights without
  # depending on the host locale. Case differences only break ties.
  defp sort_key(text, mode, state) do
    folded = String.downcase(text)
    # Some lowercase letters precede their uppercase mapping in Unicode.
    # Use explicit case weights instead of reversing the original bytes.
    lower = if mode == :lower, do: 0, else: 1

    tie =
      for <<cp::utf8 <- text>>, into: <<>> do
        if String.downcase(<<cp::utf8>>) == <<cp::utf8>>, do: <<lower>>, else: <<1 - lower>>
      end

    {rank({folded, tie}), Budget.string(state, folded)}
  end

  defp rank(:nan), do: {0, 0}
  defp rank(:negative_infinity), do: {1, 0}
  defp rank(:infinity), do: {3, 0}
  defp rank(value), do: {2, value}
  defp before?([], [], []), do: true
  defp before?([x | xs], [x | ys], [_ | sort]), do: before?(xs, ys, sort)

  defp before?([x | _], [y | _], [{_, _, order} | _]),
    do: if(order == "ascending", do: x < y, else: x > y)

  defp copy(id, body, ctx, state) do
    case Index.node_at(ctx.index, id) do
      %Document{} ->
        copy_children(id, body, ctx, state)

      %Element{name: name, attributes: attrs, namespaces: declared} ->
        {ids, state} = Index.select(ctx.index, id, :namespace, :node, state)

        ns =
          Enum.reduce(ids, %{}, fn n, ns ->
            %{prefix: p, uri: uri} = Index.node_at(ctx.index, n)
            Map.put(ns, if(p == "", do: nil, else: p), uri)
          end)

        # The XPath namespace axis omits undeclarations. Preserve an
        # explicit reset even when the copied element has a prefix.
        ns = if declared[nil] == "", do: Map.put(ns, nil, ""), else: ns
        parent = state.frame
        state = Result.open(state, name, ns)
        state = if body == :deep, do: attributes(attrs, state), else: state

        state =
          case body do
            :deep -> state
            {uses, _} -> AttributeSets.emit(uses, ctx, state, &run/3)
          end

        Result.close(copy_children(id, body, ctx, state), parent)

      %Attribute{name: name, value: value} ->
        Result.attribute(state, name, value)

      %Namespace{} = node ->
        Result.namespace(state, node)

      node ->
        Result.emit(state, node)
    end
  end

  defp copy_children(id, :deep, ctx, state) do
    {ids, state} = Index.select(ctx.index, id, :child, :node, state)
    Enum.reduce(ids, state, &copy(&1, :deep, ctx, &2))
  end

  defp copy_children(_, {_, body}, ctx, state), do: run(body, ctx, state)

  defp attributes(attrs, state),
    do: Enum.reduce(attrs, state, &Result.attribute(&2, &1.name, &1.value))

  defp copy_result(%Element{} = e, state) do
    parent = state.frame
    state = attributes(e.attributes, Result.open(state, e.name, e.namespaces))
    Result.close(Enum.reduce(e.children, state, &copy_result/2), parent)
  end

  defp copy_result(node, state), do: Result.emit(state, node)

  defp strip(doc, []), do: doc

  defp strip(doc, rules) do
    rules = Map.new(Enum.reverse(rules))
    %{doc | root: strip_element(doc.root, rules, false)}
  end

  defp strip_element(el, rules, preserve) do
    preserve =
      case Formata.XML.attribute(el, {"http://www.w3.org/XML/1998/namespace", "space"}) do
        "preserve" -> true
        "default" -> false
        _ -> preserve
      end

    uri = el.name.uri

    {_, strip?} =
      Enum.map([{uri, el.name.local}, {uri, :any}, :any], &Map.get(rules, &1, {-1, false}))
      |> Enum.max_by(&elem(&1, 0))

    strip = not preserve and strip?

    children =
      Enum.flat_map(Compiler.coalesce(el.children), fn
        %Element{} = child -> [strip_element(child, rules, preserve)]
        text when is_binary(text) -> if strip and Compiler.whitespace?(text), do: [], else: [text]
        node -> [node]
      end)

    %{el | children: children}
  end
end
