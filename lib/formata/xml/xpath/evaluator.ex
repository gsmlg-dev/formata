defmodule Formata.XML.XPath.Evaluator do
  @moduledoc false

  alias Formata.Error
  alias Formata.XML.{Attribute, Element, Name, ProcessingInstruction}
  alias Formata.XML.XPath.{Budget, Context, Index, Namespace, Values}

  def prepare(source, limits, id_attributes, namespaces?) do
    budget = Budget.new(Map.merge(limits, %{id_attributes: id_attributes, max_text_size: 0}))
    {index, id, budget} = build(source, budget, namespaces?)

    {:ok,
     %Context{
       index: index,
       id: id,
       ids: budget.ids,
       limits: limits,
       max_text_size: budget.max_text_size,
       namespace_nodes: namespaces?
     }}
  catch
    {:xpath_error, code, message, details} ->
      Error.error(:transform, code, message, backend: __MODULE__, format: :xml, details: details)
  end

  defp build(source, budget, namespaces?) do
    budget = if namespaces?, do: budget, else: Map.put(budget, :scope, nil)
    Index.build(source, budget)
  end

  defp index(%Context{} = prepared, budget, namespaces?) do
    if namespaces? and not prepared.namespace_nodes do
      throw(
        {:xpath_error, :namespace_axis_unavailable,
         "prepare with namespace_nodes: true to query the namespace axis", %{}}
      )
    end

    Budget.check(budget, :max_nodes, tuple_size(prepared.index))
    Budget.check(budget, :max_string_bytes, prepared.max_text_size)
    {prepared.index, prepared.id, Map.put(budget, :ids, prepared.ids)}
  end

  defp index(source, budget, namespaces?), do: build(source, budget, namespaces?)

  # Internally every node-set is a sorted list of unique occurrence IDs.
  # Scalars are never lists. Materialize the original ASTs only at the edge.
  def evaluate(source, ast, limits, result \\ :value) do
    {bindings, limits} = Map.pop(limits, :variables, %{})

    ns? =
      namespace_axis?(ast) or
        Enum.any?(bindings, fn
          {_, {:query, expr}} -> namespace_axis?(expr)
          _ -> false
        end)

    {index, id, budget} = index(source, Budget.new(limits), ns?)
    context = %{index: index, id: id, position: 1, size: 1, variables: %{}}

    {variables, budget} =
      Enum.reduce(bindings, {%{}, budget}, fn {key, value}, {vars, budget} ->
        {value, budget} =
          case value do
            {:query, expr} -> eval(expr, context, budget)
            scalar -> eval(scalar, context, budget)
          end

        {Map.put(vars, key, value), budget}
      end)

    {value, budget} = eval(ast, %{context | variables: variables}, budget)
    materialize(result, value, index, budget)
  catch
    {:xpath_error, code, message, details} ->
      Error.error(:transform, code, message, backend: __MODULE__, format: :xml, details: details)
  end

  defp materialize(:value, value, index, _) do
    if is_list(value), do: {:ok, Enum.map(value, &Index.node_at(index, &1))}, else: {:ok, value}
  end

  # Use the selected occurrence's parent links. Equal element structs may
  # inherit different namespace bindings and xml:* attributes.
  defp materialize(:element_path, value, index, budget) do
    with [id] <- value,
         %Element{} <- Index.node_at(index, id) do
      {ids, _} = Index.select(index, id, :ancestor_or_self, :any, budget)
      {:ok, Enum.reduce(ids, [], &[Index.node_at(index, &1) | &2])}
    else
      _ -> throw({:xpath_error, :invalid_selection, "XPath must select exactly one element", %{}})
    end
  end

  defp namespace_axis?({:namespace, _, _}), do: true
  defp namespace_axis?(term) when is_tuple(term), do: namespace_axis?(Tuple.to_list(term))
  defp namespace_axis?(terms) when is_list(terms), do: Enum.any?(terms, &namespace_axis?/1)
  defp namespace_axis?(_), do: false

  # Internal entry for XSLT. Node IDs, the dynamic context, and the
  # operation budget all belong to the same evaluation.
  def eval(ast, context, budget), do: run(ast, context, Budget.charge(budget))

  # XSLT passes these callbacks only for its own expression dialect.
  defp run({:document, origin, args}, context, budget),
    do: context.load_document.(origin, args, context, budget)

  defp run({:key, scope, args}, context, budget),
    do: context.lookup_key.(scope, args, context, budget)

  defp run({:format_number, scope, args}, context, budget),
    do: context.format_number.(scope, args, context, budget)

  defp run({:xslt_function, name, scope, args}, context, budget),
    do: context.xslt_function.(name, scope, args, context, budget)

  defp run({:extension, name, _}, _, _),
    do:
      throw(
        {:xpath_error, :unsupported_function, "extension functions are unsupported",
         %{name: name}}
      )

  defp run(:current, context, budget), do: {[Map.get(context, :current, context.id)], budget}

  defp run({:var, key}, context, budget) do
    {value, budget} =
      case Map.fetch(context.variables, key) do
        {:ok, value} ->
          {value, budget}

        :error when is_map_key(context, :resolve_variable) ->
          context.resolve_variable.(key, context, budget)

        :error ->
          throw({:xpath_error, :unbound_variable, "unbound XPath variable", %{name: key}})
      end

    case value do
      {:fragment, text, _} -> {value, Budget.string(budget, text)}
      text when is_binary(text) -> {text, Budget.string(budget, text)}
      ids when is_list(ids) -> {ids, Budget.charge(budget, length(ids))}
      _ -> {value, budget}
    end
  end

  defp run({:path, base, steps}, context, budget) do
    {ids, budget} =
      case base do
        :root -> {[Index.root(context.id)], budget}
        :context -> {[context.id], budget}
        expr -> eval(expr, context, budget)
      end

    walk(steps, nodes(ids), context, budget)
  end

  defp run({:filter, expr, predicates}, context, budget) do
    {value, budget} = eval(expr, context, budget)
    filter(nodes(value), predicates, context, budget)
  end

  defp run({:negate, expr}, context, budget) do
    {value, budget} = eval(expr, context, budget)
    {n, budget} = number(value, context, budget)
    {Values.negate(n), budget}
  end

  defp run({:binary, op, lhs, rhs}, context, budget) when op in ["and", "or"] do
    {value, budget} = eval(lhs, context, budget)
    short = op == "or"

    if boolean(value) == short do
      {short, budget}
    else
      {value, budget} = eval(rhs, context, budget)
      {boolean(value), budget}
    end
  end

  defp run({:binary, op, lhs, rhs}, context, budget) do
    {a, budget} = eval(lhs, context, budget)
    {b, budget} = eval(rhs, context, budget)

    cond do
      op == "|" ->
        a = nodes(a)
        b = nodes(b)
        budget = Budget.charge(budget, length(a) + length(b))
        {:lists.umerge(a, b), budget}

      op in ["=", "!=", "<", "<=", ">", ">="] ->
        compare(op, a, b, context, budget)

      true ->
        {x, budget} = number(a, context, budget)
        {y, budget} = number(b, context, budget)
        {Values.arithmetic(op, x, y), budget}
    end
  end

  defp run({:call, name, args}, context, budget), do: call(name, args, context, budget)
  defp run(text, _, budget) when is_binary(text), do: {text, Budget.string(budget, text)}
  defp run(n, _, budget), do: {n, budget}

  defp walk([], ids, _, budget), do: {ids, budget}
  defp walk(_, [], _, budget), do: {[], budget}

  # The abbreviated //child-test path can scan descendants directly.
  # Keep predicates on the child step scoped to each individual parent.
  defp walk([{:descendant_or_self, :node, []}, {:child, test, []} | tail], ids, ctx, budget),
    do: walk([{:descendant, test, []} | tail], ids, ctx, budget)

  # A single axis has unique occurrences, already in forward or reverse
  # document order. Apply predicates before normalizing reverse axes.
  defp walk([{axis, test, predicates} | tail], [id], ctx, budget) do
    {ids, budget} = step(ctx, id, axis, test, predicates, budget)
    budget = Budget.charge(budget, length(ids))

    ids =
      if axis in [:ancestor, :ancestor_or_self, :preceding, :preceding_sibling],
        do: Enum.reverse(ids),
        else: ids

    walk(tail, ids, ctx, budget)
  end

  # Overlapping descendant searches only need the outermost ranges. The
  # first scan already covered all descendant matches inside its subtree.
  defp walk([{:descendant, test, []} | tail], ids, ctx, budget) do
    {rev, _, budget} =
      Enum.reduce(ids, {[], 0, budget}, fn id, {acc, stop, budget} ->
        if id < stop do
          {acc, stop, Budget.charge(budget)}
        else
          {matches, budget} =
            Index.select(Index.current(ctx, budget), id, :descendant, test, budget)

          {Enum.reverse(matches, acc), Index.subtree_end(Index.current(ctx, budget), id), budget}
        end
      end)

    walk(tail, Enum.reverse(rev), ctx, Budget.charge(budget, length(rev)))
  end

  defp walk([{axis, test, predicates} | tail], ids, ctx, budget) do
    {selected, budget} =
      Enum.reduce(ids, {[], budget}, fn id, {acc, budget} ->
        {filtered, budget} = step(ctx, id, axis, test, predicates, budget)
        {Enum.reverse(filtered, acc), budget}
      end)

    {ids, budget} = ordered(selected, budget)
    walk(tail, ids, ctx, budget)
  end

  defp step(ctx, id, axis, test, predicates, budget) do
    take = if match?([1.0 | _], predicates), do: :first, else: :all
    {matches, budget} = Index.select(Index.current(ctx, budget), id, axis, test, budget, take)
    filter(matches, predicates, ctx, budget)
  end

  defp ordered(ids, budget) do
    budget = Budget.charge(budget, length(ids))
    {:lists.usort(ids), budget}
  end

  defp nodes(ids) when is_list(ids), do: ids
  defp nodes(_), do: throw({:xpath_error, :invalid_type, "expected an XPath node-set", %{}})

  # A new context size and new 1-based positions are computed after each
  # predicate. Step predicates run before ordering or union across parents.
  defp filter(ids, [], _, budget), do: {ids, budget}

  defp filter(ids, predicates, context, budget) do
    Enum.reduce_while(predicates, {ids, budget}, fn
      _, {[], _} = empty ->
        {:halt, empty}

      n, {ids, budget} when is_float(n) ->
        size = length(ids)
        budget = Budget.charge(budget, size)

        selected =
          if n >= 1 and n <= size and trunc(n) == n, do: [Enum.at(ids, trunc(n) - 1)], else: []

        {:cont, {selected, budget}}

      predicate, {ids, budget} ->
        context = Map.put_new(%{context | size: length(ids)}, :current, context.id)

        {rev, _, budget} =
          Enum.reduce(ids, {[], 1, budget}, fn id, {acc, position, budget} ->
            {value, budget} = eval(predicate, %{context | id: id, position: position}, budget)

            keep =
              if is_number(value) or value in [:nan, :infinity, :negative_infinity],
                do: value == position,
                else: boolean(value)

            {if(keep, do: [id | acc], else: acc), position + 1, budget}
          end)

        {:cont, {Enum.reverse(rev), budget}}
    end)
  end

  defp boolean(ids) when is_list(ids), do: ids != []
  defp boolean(value), do: Values.boolean(value)

  defp scalar([], _, budget), do: {"", budget}

  defp scalar([id | _], context, budget),
    do: Index.string(Index.current(context, budget), id, budget)

  defp scalar(value, _, budget), do: {value, budget}

  defp number(value, context, budget) do
    {value, budget} = scalar(value, context, budget)
    {Values.number(value), budget}
  end

  # XPath 1.0 §3.4. Boolean comparisons see existence. All other node-set
  # comparisons are existential, including !=. Avoid forming a product of
  # two node-sets by reducing equality to membership and order to extrema.
  defp compare(op, a, b, _, budget) when is_boolean(a) or is_boolean(b) do
    x = if is_list(a) or match?({:fragment, _, _}, a), do: boolean(a), else: a
    y = if is_list(b) or match?({:fragment, _, _}, b), do: boolean(b), else: b
    {Values.compare(op, x, y), budget}
  end

  defp compare(_, [], _, _, budget), do: {false, budget}
  defp compare(_, _, [], _, budget), do: {false, budget}

  defp compare(op, a, b, context, budget) when is_list(a) and is_list(b) do
    case op do
      "=" ->
        {short, long} = if length(a) <= length(b), do: {a, b}, else: {b, a}

        {set, budget} =
          Enum.reduce(short, {MapSet.new(), budget}, fn id, {acc, budget} ->
            {s, budget} = Index.string(Index.current(context, budget), id, budget)
            {MapSet.put(acc, s), budget}
          end)

        any_string(long, context, budget, &MapSet.member?(set, &1))

      "!=" ->
        {s, budget} = Index.string(Index.current(context, budget), hd(a), budget)

        case any_string(b, context, budget, &(&1 != s)) do
          {true, _} = found -> found
          {false, budget} -> any_string(tl(a), context, budget, &(&1 != s))
        end

      _ ->
        {bound, budget} =
          Enum.reduce(a, {:nan, budget}, fn id, {best, budget} ->
            {n, budget} = number([id], context, budget)
            if best == :nan or Values.compare(op, n, best), do: {n, budget}, else: {best, budget}
          end)

        any_string(b, context, budget, &Values.compare(op, bound, &1))
    end
  end

  defp compare(op, a, b, context, budget) when is_list(a) do
    b = if op in ["=", "!="], do: b, else: Values.number(b)
    any_string(a, context, budget, &Values.compare(op, &1, b))
  end

  defp compare(op, a, b, context, budget) when is_list(b) do
    a = if op in ["=", "!="], do: a, else: Values.number(a)
    any_string(b, context, budget, &Values.compare(op, a, &1))
  end

  defp compare(op, a, b, _, budget), do: {Values.compare(op, a, b), budget}

  defp any_string(ids, context, budget, test) do
    Enum.reduce_while(ids, {false, budget}, fn id, {_, budget} ->
      {string, budget} = Index.string(Index.current(context, budget), id, budget)
      if test.(string), do: {:halt, {true, budget}}, else: {:cont, {false, budget}}
    end)
  end

  defp call("id", [arg], context, budget) do
    {value, budget} = eval(arg, context, budget)

    ids = if is_map_key(budget, :index), do: Index.ids(budget.index, context.id), else: budget.ids

    {set, budget} =
      if is_list(value) do
        Enum.reduce(value, {MapSet.new(), budget}, fn id, {set, budget} ->
          {text, budget} = Index.string(Index.current(context, budget), id, budget)
          collect_ids(text, ids, set, budget)
        end)
      else
        collect_ids(Values.string(value), ids, MapSet.new(), budget)
      end

    ordered(MapSet.to_list(set), budget)
  end

  defp call("position", [], context, budget), do: {context.position * 1.0, budget}
  defp call("last", [], context, budget), do: {context.size * 1.0, budget}

  defp call("generate-id", [], context, budget) do
    result = "n" <> Integer.to_string(context.id)
    {result, Budget.string(budget, result)}
  end

  defp call("generate-id", [arg], context, budget) do
    {ids, budget} = eval(arg, context, budget)

    result =
      case nodes(ids) do
        [] -> ""
        [id | _] -> "n" <> Integer.to_string(id)
      end

    {result, Budget.string(budget, result)}
  end

  defp call("count", [arg], context, budget) do
    {ids, budget} = eval(arg, context, budget)
    {length(nodes(ids)) * 1.0, budget}
  end

  defp call("sum", [arg], context, budget) do
    {ids, budget} = eval(arg, context, budget)

    Enum.reduce(nodes(ids), {0.0, budget}, fn id, {sum, budget} ->
      {value, budget} = number([id], context, budget)
      {Values.arithmetic("+", sum, value), budget}
    end)
  end

  defp call(name, args, context, budget) when name in ["name", "local-name", "namespace-uri"] do
    {ids, budget} =
      case args do
        [] -> {[context.id], budget}
        [arg] -> eval(arg, context, budget)
      end

    result =
      case nodes(ids) do
        [] -> ""
        [id | _] -> node_name(Index.node_at(Index.current(context, budget), id), name)
      end

    budget = Budget.string(budget, result)
    # Validate a hand-built URI on access, avoiding repeated scans of a
    # namespace shared by every descendant of a parsed document.
    if name == "namespace-uri", do: Index.validate_text(result)
    {result, budget}
  end

  defp call(name, [arg], context, budget) when name in ["boolean", "not"] do
    {value, budget} = eval(arg, context, budget)
    {Values.call(name, [boolean(value)], budget.max_string_bytes), budget}
  end

  defp call("lang", [arg], context, budget) do
    {value, budget} = eval(arg, context, budget)
    {value, budget} = scalar(value, context, budget)
    {lang, budget} = Index.language(Index.current(context, budget), context.id, budget)
    test = String.downcase(Values.string(value), :ascii)

    result =
      if lang in [nil, ""] do
        false
      else
        actual = String.downcase(lang, :ascii)
        actual == test or String.starts_with?(actual, test <> "-")
      end

    {result, budget}
  end

  defp call(name, [], context, budget)
       when name in ["string", "number", "normalize-space", "string-length"] do
    {text, budget} = Index.string(Index.current(context, budget), context.id, budget)
    {Values.call(name, [text], budget.max_string_bytes), budget}
  end

  defp call(name, args, context, budget) do
    {values, {budget, _}} =
      Enum.map_reduce(args, {budget, 0}, fn arg, {budget, size} ->
        {value, budget} = eval(arg, context, budget)
        {value, budget} = scalar(value, context, budget)
        size = if name == "concat", do: size + byte_size(Values.string(value)), else: size
        Budget.check(budget, :max_string_bytes, size)
        {value, {budget, size}}
      end)

    result = Values.call(name, values, budget.max_string_bytes)
    {result, if(is_binary(result), do: Budget.string(budget, result), else: budget)}
  end

  # Scan XML whitespace without building a list of potentially millions of tokens.
  defp collect_ids("", _, set, budget), do: {set, budget}

  defp collect_ids(<<c, rest::binary>>, ids, set, budget) when c in [9, 10, 13, 32],
    do: collect_ids(rest, ids, set, budget)

  defp collect_ids(input, ids, set, budget) do
    {key, rest} =
      case :binary.match(input, [" ", "\t", "\n", "\r"]) do
        {n, 1} ->
          <<token::binary-size(^n), _, rest::binary>> = input
          {token, rest}

        :nomatch ->
          {input, ""}
      end

    budget = Budget.charge(budget)

    set =
      case Map.fetch(ids, key) do
        {:ok, id} -> MapSet.put(set, id)
        :error -> set
      end

    collect_ids(rest, ids, set, budget)
  end

  defp node_name(%Namespace{prefix: p}, kind) when kind != "namespace-uri", do: p
  defp node_name(%Element{name: name}, kind), do: expanded_name(name, kind)
  defp node_name(%Attribute{name: name}, kind), do: expanded_name(name, kind)
  defp node_name(%ProcessingInstruction{target: t}, kind) when kind != "namespace-uri", do: t
  defp node_name(_, _), do: ""

  defp expanded_name(%Name{uri: uri}, "namespace-uri"), do: uri || ""
  defp expanded_name(%Name{prefix: p, local: l}, "name") when is_binary(p), do: p <> ":" <> l
  defp expanded_name(%Name{local: local}, _), do: local
end
