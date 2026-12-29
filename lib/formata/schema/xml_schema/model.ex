defmodule Formata.Schema.XMLSchema.Model do
  @moduledoc false

  alias Formata.Schema.XMLSchema.Node

  @xsd "http://www.w3.org/2001/XMLSchema"

  # First sets map expanded names to the schema position that can consume
  # them. Separate occurrences of one declaration share its position.
  def leaf(decl, min, max) do
    first = if max == 0, do: %{}, else: %{decl.name => decl.path}

    %{
      kind: :element,
      decl: decl,
      first: first,
      min: min,
      max: max,
      nullable: min == 0,
      path: decl.path,
      size: 1,
      variable: min != max,
      splits: false
    }
  end

  def group(tag, members, min, max, node) do
    # A 0..0 particle is absent. In particular it cannot supply an empty
    # alternative to a required choice.
    members = if max == 0, do: [], else: Enum.reject(members, &(&1.max == 0))

    {first, nullable} =
      if tag == "sequence" do
        Enum.reduce_while(members, {%{}, true}, fn p, {acc, _} ->
          entry = {merge(acc, p.first, node), p.nullable}
          if p.nullable, do: {:cont, entry}, else: {:halt, entry}
        end)
      else
        first = Enum.reduce(members, %{}, &merge(&2, &1.first, node))

        empty =
          if tag == "choice",
            do: Enum.any?(members, & &1.nullable),
            else: Enum.all?(members, & &1.nullable)

        {first, empty}
      end

    # Nullable repetitions can be padded by empty matches to satisfy their
    # minimum. Count only repetitions that actually consume input.
    min = if nullable, do: 0, else: min
    variable = Enum.any?(members, & &1.variable)
    splits = Enum.any?(members, & &1.splits) or ((max == :unbounded or max > 1) and variable)

    %{
      kind: tag,
      members: members,
      min: min,
      max: max,
      variable: variable or min != max,
      splits: splits,
      nullable: min == 0,
      first: if(max == 0, do: %{}, else: first),
      size: Enum.reduce(members, 1, &(&1.size + &2)),
      path: node.path
    }
  end

  def combine(nil, p, _), do: p
  def combine(p, nil, _), do: p

  def combine(a, b, node) do
    if a.kind == "all" or b.kind == "all",
      do: Node.fail(node, :invalid_schema, "cannot concatenate xs:all")

    group("sequence", [a, b], 1, 1, node)
  end

  def check(nil, _, _), do: :ok

  def check(p, registry, node) do
    consistent(p, registry, %{}, node)
    follow(p, %{})
  end

  defp consistent(%{kind: :element, decl: decl}, registry, seen, node) do
    type =
      case decl do
        %{ref: true} ->
          global = Map.fetch!(registry, {:element, decl.name})

          case global.attrs["type"] do
            nil -> if Node.children(global) == [], do: {@xsd, "anyType"}, else: global.path
            name -> Node.qname(global, name)
          end

        %{identity: key} ->
          key
      end

    case Map.fetch(seen, decl.name) do
      {:ok, ^type} ->
        seen

      {:ok, _} ->
        Node.fail(node, :inconsistent_declaration, "different types for the same element name")

      :error ->
        Map.put(seen, decl.name, type)
    end
  end

  defp consistent(p, registry, seen, node) do
    Enum.reduce(p.members, seen, &consistent(&1, registry, &2, node))
  end

  # At every optional boundary there must be a unique particle for the
  # next element. Repetition counts remain integers, never expanded trees.
  defp follow(%{max: 0}, _), do: :ok

  defp follow(p, after_set) do
    if p.min != p.max, do: merge(p.first, after_set, p)
    # Inside a fixed-count group the last run is followed by a different
    # set than earlier runs. An optional member must be safe in both.
    next =
      if p.max == :unbounded or p.max > 1 do
        Map.merge(after_set, p.first, fn
          _, pos, pos -> pos
          _, _, _ -> :multiple_positions
        end)
      else
        after_set
      end

    case p.kind do
      "sequence" ->
        Enum.reduce(Enum.reverse(p.members), next, fn item, tail ->
          follow(item, tail)
          if item.nullable, do: merge(item.first, tail, item), else: item.first
        end)

      "choice" ->
        Enum.each(p.members, &follow(&1, next))

      _ ->
        :ok
    end
  end

  defp merge(a, b, node) do
    Map.merge(a, b, fn
      _, pos, pos ->
        pos

      name, _, _ ->
        Node.fail(node, :ambiguous_content, "ambiguous XSD content model", %{name: name})
    end)
  end

  def match(nil, [], remaining), do: {[], remaining}
  def match(nil, [item | _], _), do: unexpected(item, nil)

  def match(p, input, remaining) do
    case repeat(p, input, [], 0, remaining) do
      {[], matched, remaining} -> {Enum.reverse(matched), remaining}
      {[item | _], _, left} -> recover(p, input, left, fn -> unexpected(item, p) end)
    end
  catch
    {:missing, required, at, left} ->
      recover(p, input, left, fn -> missing(required, at) end)
  end

  defp repeat(p, input, matched, count, remaining) do
    remaining = charge(remaining, p)

    cond do
      count == p.max ->
        {input, matched, remaining}

      starts?(p, input) ->
        {tail, acc, remaining} = once(p, input, matched, remaining)
        repeat(p, tail, acc, count + 1, remaining)

      count >= p.min ->
        {input, matched, remaining}

      true ->
        throw({:missing, p, input, remaining})
    end
  end

  defp once(%{kind: :element, decl: decl}, [item | tail], matched, remaining),
    do: {tail, [{decl, item} | matched], remaining}

  defp once(%{kind: "sequence", members: members}, input, matched, remaining) do
    Enum.reduce(members, {input, matched, remaining}, fn p, {tail, acc, budget} ->
      repeat(p, tail, acc, 0, budget)
    end)
  end

  defp once(%{kind: "choice", members: members}, input, matched, remaining) do
    Enum.reduce_while(members, remaining, fn p, budget ->
      if starts?(p, input),
        do: {:halt, repeat(p, input, matched, 0, budget)},
        else: {:cont, charge(budget, p)}
    end)
  end

  defp once(%{kind: "all", members: members} = p, input, matched, remaining) do
    remaining = charge(remaining, p, length(members))
    available = Map.new(members, &{&1.decl.name, &1})
    {rest, matched, remaining, unused} = all(available, input, matched, remaining)

    Enum.each(members, fn p ->
      if p.min == 1 and Map.has_key?(unused, p.decl.name), do: missing(p, rest)
    end)

    {rest, matched, remaining}
  end

  defp all(available, [{name, _, _} = item | tail] = input, acc, budget) do
    case Map.pop(available, name) do
      {nil, _} -> {input, acc, budget, available}
      {p, rest} -> all(rest, tail, [{p.decl, item} | acc], charge(budget, p))
    end
  end

  defp all(available, [], acc, budget), do: {[], acc, budget, available}

  # Unique particle attribution identifies each declaration, but not the
  # boundaries of its repetitions. E.g. (a{1,3}){2} can match "aa" as a+a.
  # Only retry a failed greedy match if such a split is possible.
  defp recover(%{splits: true} = p, input, remaining, fail) do
    {ends, remaining} = paths(p, %{0 => {input, []}}, remaining)

    case Map.fetch(ends, length(input)) do
      {:ok, {[], matched}} -> {Enum.reverse(matched), remaining}
      :error -> fail.()
    end
  end

  defp recover(_, _, _, fail), do: fail.()

  # Map reachable offsets to a single witness each. Once the minimum has
  # been met, revisiting an offset with fewer repetitions left adds no paths.
  defp paths(p, states, remaining), do: paths(p, states, 0, %{}, remaining)

  defp paths(p, states, count, ends, remaining) do
    remaining = charge(remaining, p, map_size(states))

    {states, ends} =
      if count < p.min do
        {states, ends}
      else
        fresh = Map.reject(states, fn {i, _} -> Map.has_key?(ends, i) end)
        {fresh, Map.merge(ends, fresh)}
      end

    if count == p.max or map_size(states) == 0 do
      {ends, remaining}
    else
      {next, remaining} = step(p, states, remaining)
      paths(p, next, count + 1, ends, remaining)
    end
  end

  defp step(%{kind: :element, decl: decl} = p, states, remaining) do
    next =
      for {i, {[item | tail] = input, matched}} <- states,
          starts?(p, input),
          into: %{},
          do: {i + 1, {tail, [{decl, item} | matched]}}

    {next, remaining}
  end

  defp step(%{kind: "sequence", members: members}, states, remaining) do
    Enum.reduce_while(members, {states, remaining}, fn p, {states, budget} ->
      case paths(p, states, budget) do
        {next, _} = result when map_size(next) == 0 -> {:halt, result}
        result -> {:cont, result}
      end
    end)
  end

  defp step(%{kind: "choice", members: members}, states, remaining) do
    Enum.reduce(members, {%{}, remaining}, fn p, {ends, budget} ->
      {next, budget} = paths(p, states, budget)
      {Map.merge(ends, next), budget}
    end)
  end

  defp starts?(_, []), do: false
  defp starts?(p, [{key, _, _} | _]), do: Map.has_key?(p.first, key)

  defp charge(n, p, amount \\ 1)
  defp charge(n, _, amount) when n >= amount, do: n - amount

  defp charge(_, p, _),
    do: throw({:model_error, :limit_exceeded, nil, p, %{limit: :max_operations}})

  defp unexpected({name, _, i}, p),
    do: throw({:model_error, :unexpected_element, i, p, %{name: name}})

  defp missing(p, input) do
    i =
      case input do
        [] -> nil
        [{_, _, i} | _] -> i
      end

    throw({:model_error, :missing_element, i, p, %{expected: Map.keys(p.first) |> Enum.take(16)}})
  end
end
