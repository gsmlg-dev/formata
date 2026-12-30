defmodule Formata.Schema.XMLSchema.Model do
  @moduledoc false

  alias Formata.Schema.XMLSchema.{Node, Wildcard}

  @xsd "http://www.w3.org/2001/XMLSchema"

  # Index exact and finite-wildcard positions by namespace, then by local
  # name. Broad wildcards (##any or ##other) stay symbolic. At most one can
  # occur in a deterministic first set because any two overlap.
  @empty {%{}, %{}}

  def leaf(decl, min, max) do
    wildcard? = match?(%{kind: :wildcard}, decl)

    %{
      kind: if(wildcard?, do: :wildcard, else: :element),
      decl: decl,
      first: first(decl, max, decl.path),
      min: min,
      declared_min: min,
      max: max,
      nullable: min == 0,
      path: decl.path,
      size:
        if(wildcard?,
          do: Wildcard.size(decl),
          else: 1 + map_size(Map.get(decl, :substitutes, %{}))
        ),
      variable: min != max,
      splits: false
    }
  end

  defp first(_, 0, _), do: @empty

  defp first(%{kind: :wildcard, namespace: %MapSet{} = names}, _, pos),
    do: {Map.new(names, &{&1, %{wildcard: pos}}), %{}}

  defp first(%{kind: :wildcard, namespace: constraint}, _, pos),
    do: {%{}, %{constraint => pos}}

  defp first(%{substitutes: members, name: name}, _, pos) do
    Enum.reduce(members, first(%{name: name}, 1, pos), fn {{ns, local}, _}, {buckets, broad} ->
      {Map.update(buckets, ns, %{local => pos}, &Map.put(&1, local, pos)), broad}
    end)
  end

  defp first(%{name: {ns, local}}, _, pos), do: {%{ns => %{local => pos}}, %{}}

  # References to one named group share the original declarations and error
  # paths, but each expanded particle needs a distinct position for UPA.
  # A named model group is a template. UPA applies to the assembled
  # content model (§3.8.6), where each particle has its own position.
  def reference(model, min, max, node, :template),
    do: group(model.kind, model.members, min, max, node, :template)

  def reference(model, min, max, node, :content) do
    {members, _} = positions(model.members, node.path, 0)
    group(model.kind, members, min, max, node)
  end

  defp positions(members, path, count) do
    Enum.map_reduce(members, count, fn
      %{decl: decl} = p, i ->
        {%{p | first: first(decl, p.max, {:ref, path, i})}, i + 1}

      p, i ->
        {inner, i} = positions(p.members, path, i)
        {group(p.kind, inner, p.declared_min, p.max, p), i}
    end)
  end

  def group(tag, members, min, max, node, context \\ :content) do
    check_at = if context == :content, do: node

    # A 0..0 particle is absent. In particular it cannot supply an empty
    # alternative to a required choice.
    members = if max == 0, do: [], else: Enum.reject(members, &(&1.max == 0))

    {first, nullable} =
      if tag == "sequence" do
        Enum.reduce_while(members, {@empty, true}, fn p, {acc, _} ->
          entry = {merge(acc, p.first, check_at), p.nullable}
          if p.nullable, do: {:cont, entry}, else: {:halt, entry}
        end)
      else
        first = Enum.reduce(members, @empty, &merge(&2, &1.first, check_at))

        empty =
          if tag == "choice",
            do: Enum.any?(members, & &1.nullable),
            else: Enum.all?(members, & &1.nullable)

        {first, empty}
      end

    # Nullable repetitions can be padded by empty matches to satisfy their
    # minimum. Count only repetitions that actually consume input.
    declared_min = min
    min = if nullable, do: 0, else: min
    variable = Enum.any?(members, & &1.variable)
    splits = Enum.any?(members, & &1.splits) or ((max == :unbounded or max > 1) and variable)

    %{
      kind: tag,
      members: members,
      declared_min: declared_min,
      min: min,
      max: max,
      variable: variable or min != max,
      splits: splits,
      nullable: min == 0,
      first: if(max == 0, do: @empty, else: first),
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
    if node.tag != "group", do: follow(p, @empty)
  end

  defp consistent(%{kind: :wildcard}, _, seen, _), do: seen

  defp consistent(%{kind: :element, decl: decl}, registry, seen, node) do
    type =
      case decl do
        %{identity: key} when not is_nil(key) ->
          key

        %{ref: true} ->
          global = Map.fetch!(registry, {:element, decl.name})

          case global.attrs["type"] do
            nil ->
              if Enum.any?(Node.children(global), &(&1.tag in ["simpleType", "complexType"])),
                do: global.path,
                else: {@xsd, "anyType"}

            name ->
              Node.qname(global, name)
          end
      end

    seen = record(seen, decl.name, type, node)

    Enum.reduce(Map.get(decl, :substitutes, %{}), seen, fn {name, type}, acc ->
      record(acc, name, type, node)
    end)
  end

  defp consistent(p, registry, seen, node) do
    Enum.reduce(p.members, seen, &consistent(&1, registry, &2, node))
  end

  defp record(seen, name, type, node) do
    case Map.fetch(seen, name) do
      {:ok, ^type} ->
        seen

      {:ok, _} ->
        Node.fail(node, :inconsistent_declaration, "different types for the same element name")

      :error ->
        Map.put(seen, name, type)
    end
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
        merge(after_set, p.first, nil)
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

  # A nil node joins possible successors of different repetitions. Keep
  # all positions but defer checking until an optional particle meets them.
  defp merge({a, broad_a}, {b, broad_b}, node) do
    if node do
      check_overlap(broad_a, b, node)
      check_overlap(broad_b, a, node)

      if broad_a != %{} and broad_b != %{} and broad_a != broad_b,
        do: ambiguous(node, :wildcard)
    end

    buckets =
      Map.merge(a, b, fn ns, left, right ->
        bucket = merge_positions(left, right, ns, node)

        if node && map_size(bucket) > 1 && Map.has_key?(bucket, :wildcard),
          do: ambiguous(node, {ns, :wildcard})

        bucket
      end)

    {buckets, merge_positions(broad_a, broad_b, :wildcard, node)}
  end

  defp merge_positions(a, b, ns, node) do
    Map.merge(a, b, fn
      _, pos, pos -> pos
      _, _, _ when is_nil(node) -> :multiple_positions
      name, _, _ -> ambiguous(node, {ns, name})
    end)
  end

  defp check_overlap(broad, buckets, node) when map_size(broad) > 0 do
    Enum.each(buckets, fn {ns, _} ->
      if broad?(broad, ns), do: ambiguous(node, {ns, :wildcard})
    end)
  end

  defp check_overlap(_, _, _), do: :ok

  defp broad?(broad, ns) do
    Map.has_key?(broad, :any) or
      (ns != nil and map_size(broad) > 0 and
         (map_size(broad) > 1 or not Map.has_key?(broad, {:other, ns})))
  end

  defp ambiguous(node, name),
    do: Node.fail(node, :ambiguous_content, "ambiguous XSD content model", %{name: name})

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

  defp once(%{decl: decl}, [item | tail], matched, remaining),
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
    remaining = charge(remaining, p, p.size - 1)
    available = Map.new(members, &{&1.decl.name, &1})
    # Each head and its substitutes consume the same xs:all slot.
    aliases =
      for m <- members,
          {name, _} <- Map.get(m.decl, :substitutes, %{}),
          into: %{},
          do: {name, m.decl.name}

    {rest, matched, remaining, unused} = all(available, aliases, input, matched, remaining)

    Enum.each(members, fn p ->
      if p.min == 1 and Map.has_key?(unused, p.decl.name), do: missing(p, rest)
    end)

    {rest, matched, remaining}
  end

  defp all(available, aliases, [{name, _, _} = item | tail] = input, acc, budget) do
    case Map.pop(available, Map.get(aliases, name, name)) do
      {nil, _} -> {input, acc, budget, available}
      {p, rest} -> all(rest, aliases, tail, [{p.decl, item} | acc], charge(budget, p))
    end
  end

  defp all(available, _, [], acc, budget), do: {[], acc, budget, available}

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

  defp step(%{decl: decl} = p, states, remaining) do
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

  defp starts?(%{first: {buckets, broad}}, [{{ns, local}, _, _} | _]) do
    bucket = Map.get(buckets, ns, %{})
    Map.has_key?(bucket, local) or Map.has_key?(bucket, :wildcard) or broad?(broad, ns)
  end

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

    {buckets, broad} = p.first

    expected =
      buckets
      |> Stream.flat_map(fn {ns, entries} ->
        Stream.map(entries, fn {key, _} -> {ns, key} end)
      end)
      |> Stream.concat(Map.keys(broad))
      |> Enum.take(16)

    throw({:model_error, :missing_element, i, p, %{expected: expected}})
  end
end
