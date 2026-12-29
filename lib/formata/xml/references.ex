defmodule Formata.XML.References do
  @moduledoc false

  alias Formata.XML.Syntax

  # XML 1.0 §§2.11, 3.3.3, 4.1 and 4.6. Normalize only literal whitespace,
  # never the character produced by a reference. Input bytes have already
  # passed the parser's UTF-8 and XML Char checks.
  @spec decode(binary, :text | :attribute) ::
          {:ok, binary} | {:error, atom, binary, non_neg_integer}
  def decode(input, mode) do
    special =
      case mode do
        :text -> ["&", "\r", "]]>"]
        :attribute -> ["&", "\r", "\n", "\t", "<"]
      end

    case :binary.match(input, special) do
      :nomatch ->
        {:ok, input}

      {offset, _} ->
        <<prefix::binary-size(^offset), rest::binary>> = input
        scan(rest, mode, prefix, byte_size(input))
    end
  end

  # A single append-only binary avoids an iolist cell per reference.
  defp scan(<<>>, _, acc, _), do: {:ok, acc}

  defp scan(<<"&", rest::binary>>, mode, acc, size) do
    case reference(rest) do
      {codepoint, tail} -> scan(tail, mode, <<acc::binary, codepoint::utf8>>, size)
      {:error, code, message} -> {:error, code, message, size - byte_size(rest) - 1}
    end
  end

  defp scan(<<"]]>", rest::binary>>, :text, _, size),
    do: {:error, :syntax, "literal ]]> in XML character data", size - byte_size(rest) - 3}

  defp scan(<<"<", rest::binary>>, :attribute, _, size),
    do: {:error, :syntax, "literal < in an XML attribute", size - byte_size(rest) - 1}

  defp scan(<<"\r\n", rest::binary>>, mode, acc, size),
    do: scan(rest, mode, <<acc::binary, line_break(mode)>>, size)

  defp scan(<<"\r", rest::binary>>, mode, acc, size),
    do: scan(rest, mode, <<acc::binary, line_break(mode)>>, size)

  defp scan(<<c, rest::binary>>, :attribute, acc, size) when c in [?\t, ?\n],
    do: scan(rest, :attribute, <<acc::binary, 32>>, size)

  defp scan(<<c, rest::binary>>, mode, acc, size),
    do: scan(rest, mode, <<acc::binary, c>>, size)

  defp line_break(:text), do: ?\n
  defp line_break(:attribute), do: 32

  defp reference(<<"amp;", rest::binary>>), do: {?&, rest}
  defp reference(<<"lt;", rest::binary>>), do: {?<, rest}
  defp reference(<<"gt;", rest::binary>>), do: {?>, rest}
  defp reference(<<"apos;", rest::binary>>), do: {?', rest}
  defp reference(<<"quot;", rest::binary>>), do: {?", rest}
  defp reference(<<"#x", rest::binary>>), do: digits(rest, 16, nil)
  defp reference(<<"#", rest::binary>>), do: digits(rest, 10, nil)

  defp reference(rest) do
    case Syntax.take_name(rest) do
      {name, <<";", _::binary>>} ->
        if Syntax.valid_ncname?(name),
          do: {:error, :unknown_entity, "undeclared XML entity"},
          else: malformed()

      _ ->
        malformed()
    end
  end

  # Stop as soon as the scalar is out of range. Leading zeroes are legal
  # and do not grow the accumulator, even for very long references.
  defp digits(_, _, value) when is_integer(value) and value > 0x10FFFF, do: invalid_char()

  defp digits(<<";", rest::binary>>, _, value) when is_integer(value) do
    if Syntax.valid_char?(value), do: {value, rest}, else: invalid_char()
  end

  defp digits(<<c, rest::binary>>, radix, value) when c in ?0..?9,
    do: digits(rest, radix, (value || 0) * radix + (c - ?0))

  defp digits(<<c, rest::binary>>, 16, value) when c in ?a..?f,
    do: digits(rest, 16, (value || 0) * 16 + (c - ?a + 10))

  defp digits(<<c, rest::binary>>, 16, value) when c in ?A..?F,
    do: digits(rest, 16, (value || 0) * 16 + (c - ?A + 10))

  defp digits(_, _, _), do: malformed()

  defp malformed, do: {:error, :invalid_reference, "invalid XML reference"}
  defp invalid_char, do: {:error, :invalid_character, "invalid XML character reference"}
end
