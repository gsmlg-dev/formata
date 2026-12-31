defmodule Formata.XML.XSLT.Keys do
  @moduledoc false
  alias Formata.XML.XPath.{Budget, Evaluator, Index, Values}
  alias Formata.XML.XSLT.{Expression, Result}

  def init(state) do
    Map.merge(state, %{keys: %{}, key_entries: 0, key_bytes: 0, indexed_keys: MapSet.new()})
  end

  # Each document owns a key table. Loading an XML resource in a key use
  # expression must not recursively build that resource's keys.
  defp ensure_index(ctx, state) do
    root = Index.root(ctx.id)

    if MapSet.member?(state.indexed_keys, root) do
      state
    else
      ctx = %{Map.delete(ctx, :current) | id: root, position: 1, size: 1}
      state = build(ctx, state)
      %{state | indexed_keys: MapSet.put(state.indexed_keys, root)}
    end
  end

  defp build(ctx, state) do
    Enum.reduce(state.program.keys, state, fn {name, patterns, use_expr}, state ->
      Enum.reduce(patterns, state, fn {query, _}, state ->
        {ids, state} = Evaluator.eval(query, ctx, state)

        Enum.reduce(ids, state, fn id, state ->
          {value, state} = Evaluator.eval(use_expr, %{ctx | id: id}, state)

          reduce_strings(value, ctx, state, fn text, state ->
            insert(Budget.charge(state), {ctx.id, name, text}, id)
          end)
        end)
      end)
    end)
  end

  # A value shared by many nodes occupies one key and several associations.
  # Overlapping match patterns can encounter the same association twice.
  defp insert(state, {_, _, text} = key, id) do
    existing = Map.get(state.keys, key)

    if existing && MapSet.member?(existing, id) do
      state
    else
      entries = state.key_entries + 1
      bytes = if existing, do: state.key_bytes, else: state.key_bytes + byte_size(text)
      Result.limit(state, :max_key_entries, entries)
      Result.limit(state, :max_key_bytes, bytes)
      ids = MapSet.put(existing || MapSet.new(), id)
      %{state | keys: Map.put(state.keys, key, ids), key_entries: entries, key_bytes: bytes}
    end
  end

  def lookup(scope, [key, expr], ctx, state) do
    {raw, state} = Evaluator.eval({:call, "string", [key]}, ctx, state)
    name = Expression.key(raw, scope)
    {value, state} = Evaluator.eval(expr, ctx, state)
    state = ensure_index(ctx, state)
    root = Index.root(ctx.id)

    state =
      reduce_strings(value, ctx, Map.put(state, :hits, MapSet.new()), fn text, state ->
        case Map.fetch(state.keys, {root, name, text}) do
          :error ->
            Budget.charge(state)

          {:ok, ids} ->
            state = Budget.charge(state, MapSet.size(ids))
            %{state | hits: MapSet.union(state.hits, ids)}
        end
      end)

    {set, state} = Map.pop!(state, :hits)
    {Enum.sort(set), state}
  end

  defp reduce_strings(ids, ctx, state, fun) when is_list(ids) do
    Enum.reduce(ids, state, fn id, s ->
      {str, s} = Index.string(Index.current(ctx, s), id, s)
      fun.(str, s)
    end)
  end

  defp reduce_strings(value, _, state, fun), do: fun.(Values.string(value), state)
end
