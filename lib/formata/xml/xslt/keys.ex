defmodule Formata.XML.XSLT.Keys do
  @moduledoc false
  alias Formata.XML.XPath.{Budget, Evaluator, Index, Values}
  alias Formata.XML.XSLT.Expression

  def build(declarations, ctx, state) do
    Enum.reduce(declarations, Map.put(state, :keys, %{}), fn {name, patterns, use_expr}, state ->
      Enum.reduce(patterns, state, fn {query, _}, state ->
        {ids, state} = Evaluator.eval(query, ctx, state)

        Enum.reduce(ids, state, fn id, state ->
          {value, state} = Evaluator.eval(use_expr, %{ctx | id: id}, state)

          reduce_strings(value, ctx, state, fn text, state ->
            key = {name, text}
            keys = Map.update(state.keys, key, MapSet.new([id]), &MapSet.put(&1, id))
            Budget.charge(%{state | keys: keys})
          end)
        end)
      end)
    end)
  end

  def lookup(scope, [key, expr], ctx, state) do
    {raw, state} = Evaluator.eval({:call, "string", [key]}, ctx, state)
    name = Expression.key(raw, scope)
    {value, state} = Evaluator.eval(expr, ctx, state)

    state =
      reduce_strings(value, ctx, Map.put(state, :hits, MapSet.new()), fn text, state ->
        case Map.fetch(state.keys, {name, text}) do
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
      {str, s} = Index.string(ctx.index, id, s)
      fun.(str, s)
    end)
  end

  defp reduce_strings(value, _, state, fun), do: fun.(Values.string(value), state)
end
