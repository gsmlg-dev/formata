defmodule Formata.Schema.XMLInference.Scalar do
  @moduledoc false

  alias Formata.Schema.XMLSchema.Simple

  def type(_, :string), do: "xs:string"

  def type(values, :infer) do
    values
    |> Enum.reduce_while(nil, fn value, current ->
      case merge(current, classify(value)) do
        "string" -> {:halt, "string"}
        type -> {:cont, type}
      end
    end)
    |> case do
      nil -> "xs:string"
      type -> "xs:" <> type
    end
  end

  defp merge(nil, b), do: b
  defp merge(a, a), do: a
  defp merge("decimal", "integer"), do: "decimal"
  defp merge("integer", "decimal"), do: "decimal"
  defp merge(_, _), do: "string"

  # Don't interpret padded IDs, surrounding whitespace or very large
  # digit strings as numbers. Use the XSD engine to verify calendar ranges.
  defp classify(value) when value in ["true", "false"], do: "boolean"
  defp classify(value) when byte_size(value) > 256, do: "string"

  defp classify(value) do
    cond do
      Regex.match?(~r/\A-?(?:0|[1-9][0-9]*)\z/, value) -> "integer"
      Regex.match?(~r/\A-?(?:0|[1-9][0-9]*)\.[0-9]+\z/, value) -> "decimal"
      Regex.match?(~r/\A[0-9]{4}-[0-9]{2}-[0-9]{2}T/, value) -> calendar(value, "dateTime")
      Regex.match?(~r/\A[0-9]{4}-[0-9]{2}-[0-9]{2}/, value) -> calendar(value, "date")
      Regex.match?(~r/\A[0-9]{2}:[0-9]{2}:[0-9]{2}/, value) -> calendar(value, "time")
      true -> "string"
    end
  end

  defp calendar(value, name) do
    {:ok, type} = Simple.builtin(name)

    if not String.contains?(value, [" ", "\n", "\r", "\t"]) and
         match?({:ok, _}, Simple.parse(type, value)),
       do: name,
       else: "string"
  end
end
