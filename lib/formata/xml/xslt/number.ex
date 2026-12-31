defmodule Formata.XML.XSLT.Number do
  @moduledoc false
  alias Formata.XML.{Attribute, Comment, Document, Element, ProcessingInstruction}
  alias Formata.XML.XPath.{Budget, Evaluator, Index, Namespace, Numbers}
  alias Formata.XML.XSLT.{Expression, Result}
  import Formata.XML.XSLT, only: [fail: 2]

  @options ~w(format lang letter-value grouping-separator grouping-size)
  @allowed ~w(level count from value) ++ @options

  def compile(%{attrs: attrs, children: children} = node, ctx) do
    level = attrs["level"] || "single"

    if children != [] or level not in ~w(single multiple any),
      do:
        fail(:invalid_stylesheet, "expected empty xsl:number with level single, multiple or any")

    if not node.forward and Map.keys(attrs) -- @allowed != [],
      do: fail(:unsupported_feature, "unsupported attribute on xsl:number")

    expr = if v = attrs["value"], do: Expression.parse(v, ctx)
    count = if v = attrs["count"], do: Expression.patterns(v, ctx)
    from = if v = attrs["from"], do: Expression.patterns(v, ctx)
    options = for k <- @options, v = attrs[k], do: {k, Expression.avt(v, ctx)}
    {expr, level, count, from, options}
  end

  def execute({nil, level, count, from, options}, ctx, state, avt) do
    {list, state} = positions(level, count, from, ctx, state)
    format_positions(list, options, ctx, state, avt)
  end

  def execute({expr, _, _, _, options}, ctx, state, avt) do
    {n, state} = Evaluator.eval({:call, "number", [expr]}, ctx, state)

    # XSLT 1.0 §7.7, erratum E24. Recover with the XPath string value
    # before rounding or evaluating any formatting attributes.
    if is_float(n) and n >= 0.5 do
      format_positions([trunc(Numbers.integral("round", n))], options, ctx, state, avt)
    else
      Result.emit(state, Numbers.string(n))
    end
  end

  defp format_positions(list, options, ctx, state, avt) do
    {opts, state} =
      Enum.map_reduce(options, state, fn {key, parts}, state ->
        {value, state} = avt.(parts, ctx, state)
        {{key, value}, state}
      end)

    format(list, Map.new(opts), state)
  end

  # The same count or from pattern matches a different set of occurrences
  # in each document visited during the transformation.
  defp matches(nil, state, _), do: {nil, state}

  defp matches(patterns, state, ctx) do
    cache = Map.get(state, :number_patterns, %{})

    key = {Index.root(ctx.id), patterns}

    case Map.fetch(cache, key) do
      {:ok, ids} ->
        {ids, state}

      :error ->
        {ids, state} =
          Enum.reduce(patterns, {MapSet.new(), state}, fn {path, _}, {ids, state} ->
            {found, state} = Evaluator.eval(path, ctx, state)
            {Enum.into(found, ids), Budget.charge(state, length(found))}
          end)

        {ids, Map.put(state, :number_patterns, Map.put(cache, key, ids))}
    end
  end

  defp kind(%Element{name: name}), do: {:element, name.uri, name.local}
  defp kind(%Attribute{name: name}), do: {:attribute, name.uri, name.local}
  defp kind(%Namespace{prefix: p}), do: {:namespace, p}
  defp kind(%ProcessingInstruction{target: target}), do: {:pi, target}
  defp kind(%Comment{}), do: :comment
  defp kind(%Document{}), do: :root
  defp kind(text) when is_binary(text), do: :text

  defp positions(level, pattern, origin, %{id: id} = ctx, state) do
    {count, state} = matches(pattern, state, ctx)
    {boundary, state} = matches(origin, state, ctx)
    index = Index.current(ctx, state)
    k = if is_nil(count), do: kind(Index.node_at(index, id))
    test = if count, do: &MapSet.member?(count, &1), else: &(kind(Index.node_at(index, &1)) == k)
    stop = if boundary, do: &MapSet.member?(boundary, &1), else: fn _ -> false end
    cache = Map.get(state, :number_ranks, %{})
    any = level == "any"
    key = {Index.root(id), any, pattern || k, if(any, do: origin)}
    ranks = Map.get(cache, key, %{})

    {list, ranks, state} =
      if any do
        {n, ranks, state} = rank(id, index, test, stop, ranks, state)
        {[n], ranks, state}
      else
        {ids, state} = Index.select(index, id, :ancestor_or_self, :node, state)

        ordered =
          case level do
            "single" ->
              # Xalan counts the boundary itself if it also matches count.
              match = Enum.find(ids, &(stop.(&1) or test.(&1)))

              if match && test.(match) &&
                   (state.limits.compatibility == :xalan or not stop.(match)),
                 do: [match],
                 else: []

            "multiple" ->
              ids |> Enum.take_while(&(not stop.(&1))) |> Enum.filter(test) |> Enum.reverse()
          end

        {list, {ranks, state}} =
          Enum.map_reduce(ordered, {ranks, state}, fn target, {ranks, state} ->
            {n, ranks, state} = rank(target, index, test, nil, ranks, state)
            {n, {ranks, state}}
          end)

        {list, ranks, state}
      end

    {list, Map.put(state, :number_ranks, Map.put(cache, key, ranks))}
  end

  # Memoizing requested positions makes repeated numbering in document
  # order linear. A preceding-sibling walk excludes attributes and namespaces.
  defp rank(id, index, test, stop, ranks, state) do
    {n, state} =
      case Map.fetch(ranks, id) do
        {:ok, n} ->
          {n, state}

        :error when is_nil(stop) ->
          node = Index.node_at(index, id)

          prev =
            if not (is_struct(node, Attribute) or is_struct(node, Namespace)),
              do: Index.previous(index, id)

          previous(prev, index, test, stop, ranks, 1, state)

        :error ->
          n = if test.(id), do: 1, else: 0
          previous(predecessor(id), index, test, stop, ranks, n, state)
      end

    {n, Map.put(ranks, id, n), state}
  end

  # level="any" stops at this document's root, including on a root match.
  defp predecessor(id), do: if(id != Index.root(id), do: id - 1)

  defp previous(nil, _, _, _, _, n, state), do: {n, state}

  defp previous(id, index, test, stop, ranks, n, state) do
    node = Index.node_at(index, id)
    state = Budget.charge(state)

    cond do
      is_struct(node, Attribute) or is_struct(node, Namespace) ->
        previous(predecessor(id), index, test, stop, ranks, n, state)

      stop && stop.(id) ->
        {n, state}

      Map.has_key?(ranks, id) ->
        {n + Map.fetch!(ranks, id), state}

      true ->
        prev = if stop, do: predecessor(id), else: Index.previous(index, id)
        previous(prev, index, test, stop, ranks, if(test.(id), do: n + 1, else: n), state)
    end
  end

  defp format([], _, state), do: state

  defp format(list, opts, state) do
    if opts["letter-value"] not in [nil, "alphabetic", "traditional"],
      do: fail(:invalid_stylesheet, "invalid letter-value on xsl:number")

    format = opts["format"] || "1"

    if byte_size(format) > 16_384,
      do: fail(:limit_exceeded, "xsl:number format exceeds 16,384 bytes")

    tokens = Regex.split(~r/([\p{L}\p{N}]+)/u, format, include_captures: true)

    {prefix, tokens, suffix} =
      case tokens do
        [prefix] -> {prefix, ["1"], ""}
        [prefix | rest] -> {prefix, Enum.drop(rest, -1), List.last(rest)}
      end

    group = grouping(opts["grouping-size"], opts["grouping-separator"])
    greek = state.limits.compatibility == :xalan and opts["letter-value"] == "alphabetic"
    state = Result.emit(state, prefix)

    {_, _, state} =
      Enum.reduce(list, {tokens, nil, state}, fn n, {[token | tail] = tokens, sep, state} ->
        state = if sep, do: Result.emit(state, sep), else: state
        state = Result.emit(state, render(n, token, group, greek))

        case tail do
          [] -> {tokens, sep || ".", state}
          [next_sep | rest] -> {rest, next_sep, state}
        end
      end)

    Result.emit(state, suffix)
  end

  defp grouping(size, <<_::utf8>> = separator) when is_binary(size) do
    case Numbers.parse(size) do
      n when is_float(n) and n > 0 and n == trunc(n) -> {trunc(n), separator}
      _ -> nil
    end
  end

  defp grouping(_, _), do: nil

  # Xalan uses both final sigma and sigma in its lowercase Greek sequence.
  @latin_lower List.to_tuple(~c"abcdefghijklmnopqrstuvwxyz")
  @latin_upper List.to_tuple(~c"ABCDEFGHIJKLMNOPQRSTUVWXYZ")
  @greek_lower List.to_tuple(~c"αβγδεζηθικλμνξοπρςστυφχψω")
  @greek_upper List.to_tuple(~c"ΑΒΓΔΕΖΗΘΙΚΛΜΝΞΟΠΡΣΤΥΦΧΨΩ")
  defp render(n, "a", _, _) when n > 0, do: alphabet(n, @latin_lower, "")
  defp render(n, "A", _, _) when n > 0, do: alphabet(n, @latin_upper, "")
  defp render(n, "α", _, true) when n > 0, do: alphabet(n, @greek_lower, "")
  defp render(n, "Α", _, true) when n > 0, do: alphabet(n, @greek_upper, "")
  defp render(n, "I", _, _) when n in 1..4999, do: roman(n)
  defp render(n, "i", _, _) when n in 1..4999, do: String.downcase(roman(n), :ascii)

  defp render(n, token, group, _) do
    {width, zero} = decimal(token)
    digits = Integer.to_string(n) |> String.pad_leading(width, "0")

    group_digits(digits, group, zero, [])
  end

  defp group_digits("", _, _, acc), do: IO.iodata_to_binary(Enum.reverse(acc))

  defp group_digits(<<c, rest::binary>>, group, zero, acc) do
    acc = [<<c - ?0 + zero::utf8>> | acc]

    acc =
      case group do
        {size, sep} when rest != "" and rem(byte_size(rest), size) == 0 -> [sep | acc]
        _ -> acc
      end

    group_digits(rest, group, zero, acc)
  end

  defp decimal("1"), do: {1, ?0}

  defp decimal(token) do
    [last | rest] = token |> String.to_charlist() |> Enum.reverse()

    if digit?(last) and rem(run_length(last), 10) == 2 and Enum.all?(rest, &(&1 == last - 1)),
      do: {1 + length(rest), last - 1},
      else: {1, ?0}
  end

  defp digit?(c), do: Regex.match?(~r/^\p{Nd}$/u, <<c::utf8>>)
  defp run_length(c), do: if(digit?(c), do: 1 + run_length(c - 1), else: 0)

  defp alphabet(0, _, acc), do: acc

  defp alphabet(n, letters, acc) do
    base = tuple_size(letters)
    cp = elem(letters, rem(n - 1, base))
    alphabet(div(n - 1, base), letters, <<cp::utf8, acc::binary>>)
  end

  defp roman(0), do: ""

  for {value, letters} <- [
        {1000, "M"},
        {900, "CM"},
        {500, "D"},
        {400, "CD"},
        {100, "C"},
        {90, "XC"},
        {50, "L"},
        {40, "XL"},
        {10, "X"},
        {9, "IX"},
        {5, "V"},
        {4, "IV"},
        {1, "I"}
      ] do
    defp roman(n) when n >= unquote(value), do: unquote(letters) <> roman(n - unquote(value))
  end
end
