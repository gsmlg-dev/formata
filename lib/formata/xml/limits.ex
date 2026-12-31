defmodule Formata.XML.Limits do
  @moduledoc false
  alias Formata.XML.DTD.Limits, as: DTDLimits

  @defaults Map.merge(DTDLimits.defaults(), %{
              max_bytes: 16 * 1024 * 1024,
              max_depth: 128,
              max_nodes: 100_000,
              max_attributes: 256
            })

  def parse(opts) do
    specs =
      [
        {:max_bytes, &(is_integer(&1) and &1 > 0), "a positive integer"},
        {:max_depth, &(is_integer(&1) and &1 >= 0), "a non-negative integer"},
        {:max_nodes, &(is_integer(&1) and &1 > 0), "a positive integer"},
        {:max_attributes, &(is_integer(&1) and &1 >= 0), "a non-negative integer"}
      ] ++ DTDLimits.specs()

    with :ok <- unique_options(opts),
         :ok <- Formata.Codec.check_options(opts, specs, backend: Formata.XML, format: :xml) do
      {:ok, Map.merge(@defaults, Map.new(opts))}
    end
  end

  def unique_options(opts) do
    if Keyword.keyword?(opts) and length(opts) == map_size(Map.new(opts)) do
      :ok
    else
      Formata.Error.error(:unsupported, :invalid_option, "expected unique XML keyword options",
        backend: Formata.XML,
        format: :xml
      )
    end
  end
end
