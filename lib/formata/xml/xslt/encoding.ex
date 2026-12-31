defmodule Formata.XML.XSLT.Encoding do
  @moduledoc false
  import Formata.XML.XSLT, only: [fail: 2, fail: 3]

  # Normalize only the effective declaration after merging all imports.
  def normalize(%{"encoding" => value} = output, profile) do
    encoding =
      case String.upcase(value, :ascii) do
        name when name in ~w(UTF-8 UTF-16 ISO-8859-1 US-ASCII) -> name
        "ASCII" -> "US-ASCII"
        _ when profile == :xalan -> "UTF-8"
        _ -> fail(:unsupported_feature, "unsupported XSLT output encoding", %{encoding: value})
      end

    Map.put(output, "encoding", encoding)
  end

  def normalize(output, _), do: output

  def repertoire(%{"encoding" => "ISO-8859-1"}), do: 255
  def repertoire(%{"encoding" => "US-ASCII"}), do: 127
  def repertoire(_), do: nil

  # A Latin-1 byte can require two bytes in UTF-8. A two-byte UTF-16
  # code unit can represent three UTF-8 bytes. Only the internal cap changes.
  def utf8_limit(%{"encoding" => "ISO-8859-1"}, max), do: max * 2
  def utf8_limit(%{"encoding" => "UTF-16"}, max), do: div(max * 3, 2)
  def utf8_limit(_, max), do: max

  def encode(bytes, %{"encoding" => "UTF-16"}, max) do
    # Include the byte-order mark. Count before allocating the destination.
    utf16_size(bytes, 2, max)
    {:ok, <<0xFF, 0xFE>> <> :unicode.characters_to_binary(bytes, :utf8, {:utf16, :little})}
  end

  def encode(bytes, %{"encoding" => "ISO-8859-1"}, max) do
    case :unicode.characters_to_binary(bytes, :utf8, :latin1) do
      data when is_binary(data) ->
        check(byte_size(data), max)
        {:ok, data}

      _ ->
        unrepresentable()
    end
  end

  def encode(bytes, %{"encoding" => "US-ASCII"}, _) do
    if Regex.match?(~r/[\x80-\xFF]/, bytes), do: unrepresentable()
    {:ok, bytes}
  end

  def encode(bytes, _, _), do: {:ok, bytes}

  defp utf16_size(_, n, max) when n > max, do: check(n, max)
  defp utf16_size(<<>>, _, _), do: :ok

  defp utf16_size(<<c::utf8, rest::binary>>, n, max),
    do: utf16_size(rest, n + if(c > 0xFFFF, do: 4, else: 2), max)

  defp check(actual, max) when actual <= max, do: :ok

  defp check(actual, max),
    do:
      fail(:limit_exceeded, "XSLT max_output_bytes exceeded", %{
        limit: :max_output_bytes,
        max: max,
        actual: actual
      })

  defp unrepresentable,
    do: fail(:unrepresentable, "character outside XSLT output encoding")
end
