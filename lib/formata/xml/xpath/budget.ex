defmodule Formata.XML.XPath.Budget do
  @moduledoc false

  # The budget is threaded through expression evaluation. Each predicate,
  # including those on nested paths, consumes the same remaining allowance.
  def new(limits), do: Map.put(limits, :used, 0)

  def charge(budget, cost \\ 1) do
    used = budget.used + cost
    check(budget, :max_operations, used)
    %{budget | used: used}
  end

  def string(budget, value) do
    check(budget, :max_string_bytes, byte_size(value))
    charge(budget, 1 + div(byte_size(value), 256))
  end

  def check(budget, key, actual) do
    max = Map.fetch!(budget, key)

    if actual > max do
      throw(
        {:xpath_error, :limit_exceeded, "XPath #{key} exceeded",
         %{limit: key, max: max, actual: actual}}
      )
    end
  end
end
