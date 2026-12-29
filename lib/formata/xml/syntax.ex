defmodule Formata.XML.Syntax do
  @moduledoc false

  # XML 1.0 Fifth Edition, productions [2], [4], [4a] and [5]. Use the
  # specified ranges directly: Unicode letter categories are not equivalent.
  defguardp is_xml_char(c)
            when c in [9, 10, 13] or c in 0x20..0xD7FF or c in 0xE000..0xFFFD or
                   c in 0x10000..0x10FFFF

  defguardp is_name_start(c)
            when c in ?a..?z or c in ?A..?Z or c in [?_, ?:] or
                   c in 0xC0..0xD6 or c in 0xD8..0xF6 or c in 0xF8..0x2FF or
                   c in 0x370..0x37D or c in 0x37F..0x1FFF or c in 0x200C..0x200D or
                   c in 0x2070..0x218F or c in 0x2C00..0x2FEF or c in 0x3001..0xD7FF or
                   c in 0xF900..0xFDCF or c in 0xFDF0..0xFFFD or c in 0x10000..0xEFFFF

  defguardp is_name_char(c)
            when is_name_start(c) or c in ?0..?9 or c in [?-, ?., 0xB7] or
                   c in 0x300..0x36F or c in 0x203F..0x2040

  @spec valid_char?(integer) :: boolean
  def valid_char?(c), do: is_integer(c) and is_xml_char(c)

  @spec valid_chars?(binary) :: boolean
  def valid_chars?(<<>>), do: true
  def valid_chars?(<<c::utf8, rest::binary>>) when is_xml_char(c), do: valid_chars?(rest)
  def valid_chars?(_), do: false

  @spec valid_name?(binary) :: boolean
  def valid_name?(<<c::utf8, rest::binary>>) when is_name_start(c), do: name_rest(rest) == ""
  def valid_name?(_), do: false

  @spec valid_ncname?(binary) :: boolean
  def valid_ncname?(name), do: valid_name?(name) and :binary.match(name, ":") == :nomatch

  @spec take_name(binary) :: {binary, binary}
  def take_name(<<c::utf8, rest::binary>> = input) when is_name_start(c) do
    tail = name_rest(rest)
    {binary_part(input, 0, byte_size(input) - byte_size(tail)), tail}
  end

  def take_name(input), do: {"", input}

  # XPath uses both ":" in a qualified name and "::" after an axis.
  # Stop at either separator without scanning the rest of the expression.
  @spec take_ncname(binary) :: {binary, binary}
  def take_ncname(<<c::utf8, rest::binary>> = input) when c != ?: and is_name_start(c) do
    tail = ncname_rest(rest)
    {binary_part(input, 0, byte_size(input) - byte_size(tail)), tail}
  end

  def take_ncname(input), do: {"", input}

  defp ncname_rest(<<c::utf8, rest::binary>>) when c != ?: and is_name_char(c),
    do: ncname_rest(rest)

  defp ncname_rest(rest), do: rest

  defp name_rest(<<c::utf8, rest::binary>>) when is_name_char(c), do: name_rest(rest)
  defp name_rest(rest), do: rest
end
