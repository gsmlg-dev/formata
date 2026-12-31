defmodule Formata.XML.XPath.Lexer do
  @moduledoc false

  alias Formata.XML.Syntax

  # A reusable query or prefix binding can be a slice of a large input.
  # Detach once before taking sub-binaries for names and literals.
  @spec compact(binary) :: binary
  def compact(source) do
    if :binary.referenced_byte_size(source) > 2 * byte_size(source),
      do: :binary.copy(source),
      else: source
  end

  # Distinguish a wildcard and an element named "div" from arithmetic operators
  # in the previous token's context (XPath 1.0 §3.7). Keep original offsets.
  @spec tokens(binary) :: {:ok, list} | {:error, atom, binary, non_neg_integer}
  def tokens(source) do
    {:ok, scan(compact(source), byte_size(source), false, [])}
  catch
    {__MODULE__, code, message, left} ->
      {:error, code, message, byte_size(source) - left}
  end

  defp scan("", size, _, acc), do: Enum.reverse(acc, [{:eof, size}])

  defp scan(<<c, rest::binary>>, size, infix, acc) when c in [9, 10, 13, 32],
    do: scan(rest, size, infix, acc)

  defp scan(input, size, infix, acc) do
    {token, rest} = take(input, infix)
    ends_expr = is_tuple(token) or token in [:any, ".", "..", ")", "]"]
    scan(rest, size, ends_expr, [{token, size - byte_size(input)} | acc])
  end

  for op <- ~w(and or mod div) do
    defp take(unquote(op) <> tail, true), do: {unquote(op), tail}
  end

  defp take("*" <> rest, false), do: {:any, rest}

  defp take(<<op::binary-size(2), rest::binary>>, _) when op in ~w(// .. :: != <= >=),
    do: {op, rest}

  defp take(<<q, rest::binary>> = input, _) when q in [?", ?'] do
    left = literal(rest, q, input)
    size = byte_size(rest) - byte_size(left) - 1
    {{:literal, binary_part(rest, 0, size)}, left}
  end

  defp take(<<?., c, rest::binary>> = input, _) when c in ?0..?9,
    do: number(input, digits(rest))

  defp take(<<c, rest::binary>> = input, _) when c in ?0..?9 do
    case digits(rest) do
      "." <> tail -> number(input, digits(tail))
      tail -> number(input, tail)
    end
  end

  defp take(<<c, rest::binary>>, _) when c in ~c"()[]@,./|+-=<>*", do: {<<c>>, rest}

  # A VariableReference is a single token (§3.7 [36]). Its QName must
  # immediately follow "$" and may not contain a wildcard.
  defp take("$" <> input, _) do
    case name(input) do
      {{:name, _, :any}, _} ->
        fail(input, :syntax, "expected a variable QName")

      {{:name, prefix, local}, rest} ->
        {{:var, prefix, local}, rest}
    end
  end

  defp take(input, _), do: name(input)

  defp name(""), do: fail("", :syntax, "expected a variable QName")

  defp name(input) do
    case Syntax.take_ncname(input) do
      {"", _} ->
        validate_character(input)
        fail(input, :syntax, "unexpected XPath character")

      {name, "::" <> _ = rest} ->
        {{:name, nil, name}, rest}

      {prefix, ":*" <> rest} ->
        {{:name, prefix, :any}, rest}

      {prefix, ":" <> tail} ->
        case Syntax.take_ncname(tail) do
          {"", _} ->
            if tail != "", do: validate_character(tail)
            fail(tail, :syntax, "expected a local name after the namespace prefix")

          {local, rest} ->
            {{:name, prefix, local}, rest}
        end

      {local, rest} ->
        {{:name, nil, local}, rest}
    end
  end

  defp number(input, rest),
    do: {{:number, binary_part(input, 0, byte_size(input) - byte_size(rest))}, rest}

  defp digits(<<c, rest::binary>>) when c in ?0..?9, do: digits(rest)
  defp digits(rest), do: rest

  defp literal("", _, input), do: fail(input, :syntax, "unterminated XPath string literal")
  defp literal(<<q, rest::binary>>, q, _), do: rest
  defp literal(rest, q, input), do: literal(validate_character(rest), q, input)

  defp validate_character(<<c::utf8, rest::binary>> = input) do
    if Syntax.valid_char?(c), do: rest, else: invalid(input)
  end

  defp validate_character(input), do: invalid(input)

  defp invalid(input),
    do: fail(input, :invalid_character, "invalid character in XPath expression")

  defp fail(rest, code, message), do: throw({__MODULE__, code, message, byte_size(rest)})
end
