defmodule Formata.XML.DTD.Limits do
  @moduledoc false

  @limits %{
    max_dtd_bytes: 262_144,
    max_dtd_declarations: 1_024,
    max_dtd_depth: 32,
    max_entity_depth: 16,
    max_entity_expansions: 10_000,
    max_entity_bytes: 1_048_576
  }
  def defaults, do: Map.put(@limits, :dtd, :forbid)

  def specs do
    [
      {:dtd, &(&1 in [:forbid, :internal]), ":forbid or :internal"}
      | for key <- Map.keys(@limits) do
          {key, &(is_integer(&1) and &1 >= 0), "a non-negative integer"}
        end
    ]
  end

  def check(limits, key, actual, offset) do
    max = Map.fetch!(limits, key)

    if actual > max do
      fail(:limit_exceeded, "XML #{key} exceeded", offset, %{limit: key, max: max, actual: actual})
    end
  end

  def fail(code, message, offset, details \\ %{}),
    do: throw({__MODULE__, code, message, offset, details})
end
