defmodule Formata.XML.Encoding do
  @moduledoc false

  # XML 1.0 §4.3.3 and Appendix F. An initial ASCII-compatible stream
  # remains undecided until its first markup token has been interpreted.
  # No declaration sniffing beyond the actual XML grammar is needed.
  def name(value) when byte_size(value) <= 10 do
    case String.upcase(value, :ascii) do
      name when name in ~w(UTF-8 UTF-16 UTF-16BE UTF-16LE ISO-8859-1 US-ASCII) -> name
      "ASCII" -> "US-ASCII"
      _ -> nil
    end
  end

  def name(_), do: nil

  # Delay only ambiguous prefixes. In particular, a normal <r> must be
  # emitted immediately, even when no fourth byte is available yet.
  def detect(<<0xEF, 0xBB, 0xBF, _::binary>>), do: {:utf8, 3}
  def detect(<<0, 0, 0xFE, 0xFF, _::binary>>), do: :unsupported
  def detect(<<0xFF, 0xFE, 0, 0, _::binary>>), do: :unsupported
  def detect(<<0xFF, 0xFE, _::binary-size(2), _::binary>>), do: {{:utf16, :little}, 2}
  def detect(<<0xFE, 0xFF, _::binary>>), do: {{:utf16, :big}, 2}
  def detect(<<0, ?<, 0, ??, _::binary>>), do: {{:explicit, :big}, 0}
  def detect(<<?<, 0, ??, 0, _::binary>>), do: {{:explicit, :little}, 0}
  def detect(<<0, 0, 0, ?<, _::binary>>), do: :unsupported
  def detect(<<?<, 0, 0, 0, _::binary>>), do: :unsupported

  def detect(input) when byte_size(input) < 4 do
    case input do
      <<first, _::binary>> when first in [0, 0xEF, 0xFE, 0xFF] -> :more
      "<" -> :more
      <<?<, 0, _::binary>> -> :more
      _ -> {:default, 0}
    end
  end

  def detect(_), do: {:default, 0}

  # The little-endian BOM shares its first two bytes with UTF-32LE.
  def at_eof(<<0xFF, 0xFE, _::binary>>), do: {{:utf16, :little}, 2}
  def at_eof(_), do: {:default, 0}

  def resolve(:default, "ISO-8859-1"), do: :latin1
  def resolve(:default, "US-ASCII"), do: :ascii
  def resolve(enc, name) when enc in [:default, :utf8] and name in [nil, "UTF-8"], do: :utf8
  def resolve({:utf16, _} = enc, name) when name in [nil, "UTF-16"], do: enc
  def resolve({:explicit, :big}, "UTF-16BE"), do: {:utf16, :big}
  def resolve({:explicit, :little}, "UTF-16LE"), do: {:utf16, :little}
  def resolve(_, _), do: :mismatch

  def decode(:latin1, data), do: :unicode.characters_to_binary(data, :latin1, :utf8)

  def decode(:ascii, data) do
    case Regex.run(~r/[\x80-\xFF]/, data, return: :index) do
      nil -> data
      [{at, _}] -> {:error, binary_part(data, 0, at)}
    end
  end

  def decode({_, order}, data) do
    case :unicode.characters_to_binary(data, {:utf16, order}, :utf8) do
      bytes when is_binary(bytes) -> bytes
      {:incomplete, prefix, tail} -> {:incomplete, prefix, :binary.copy(tail)}
      {:error, prefix, _} -> {:error, prefix}
    end
  end

  # Called only with validated text, before line-end, attribute and
  # character reference normalization. No per-character offset map.
  def source_size(:latin1, text), do: latin1_size(text, 0)
  def source_size({_, _}, text), do: utf16_size(text, 0)
  def source_size(_, text), do: byte_size(text)

  defp latin1_size("", size), do: size
  defp latin1_size(<<_::utf8, rest::binary>>, size), do: latin1_size(rest, size + 1)

  defp utf16_size("", size), do: size

  defp utf16_size(<<cp::utf8, rest::binary>>, size),
    do: utf16_size(rest, size + if(cp > 0xFFFF, do: 4, else: 2))
end
