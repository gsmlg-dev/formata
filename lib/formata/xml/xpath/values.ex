defmodule Formata.XML.XPath.Values do
  @moduledoc false

  alias Formata.XML.XPath.Numbers

  # XSLT 1.0 §11.1. A result tree fragment behaves like a single root node
  # when converted, even if its string-value is empty. It cannot be navigated.
  @type scalar :: boolean | binary | Numbers.t() | {:fragment, binary, list}

  @spec arity(binary) :: Range.t() | :unknown
  def arity(name) when name in ~w(last position true false), do: 0..0

  def arity(name)
      when name in ~w(name local-name namespace-uri string number string-length normalize-space),
      do: 0..1

  def arity(name) when name in ~w(id count sum boolean not lang floor ceiling round), do: 1..1
  def arity(name) when name in ~w(starts-with contains substring-before substring-after), do: 2..2
  def arity("concat"), do: 2..65_536
  def arity("substring"), do: 2..3
  def arity("translate"), do: 3..3
  def arity(_), do: :unknown

  @spec number(scalar) :: Numbers.t()
  def number({:fragment, text, _}), do: Numbers.parse(text)
  def number(true), do: 1.0
  def number(false), do: 0.0
  def number(input) when is_binary(input), do: Numbers.parse(input)
  def number(n) when is_integer(n), do: Numbers.from_integer(n)
  def number(n), do: n

  @spec string(scalar) :: binary
  def string({:fragment, text, _}), do: text
  def string(input) when is_binary(input), do: input
  def string(true), do: "true"
  def string(false), do: "false"
  def string(n), do: Numbers.string(n)

  @spec boolean(scalar) :: boolean
  def boolean({:fragment, _, _}), do: true
  def boolean(x), do: x != 0 and x not in [false, :nan, ""]

  defdelegate arithmetic(operator, x, y), to: Numbers
  defdelegate negate(n), to: Numbers

  # In equality expressions booleans take priority over numbers, then
  # strings. Relational operators always compare numeric values.
  @spec compare(binary, scalar, scalar) :: boolean
  def compare("!=", x, y), do: not compare("=", x, y)

  def compare("=", x, y) when is_boolean(x) or is_boolean(y),
    do: boolean(x) == boolean(y)

  def compare("=", {:fragment, text, _}, y), do: compare("=", text, y)
  def compare("=", x, {:fragment, text, _}), do: compare("=", x, text)
  def compare("=", x, y) when is_binary(x) and is_binary(y), do: x == y
  def compare(op, x, y), do: numeric_compare(op, number(x), number(y))

  defp numeric_compare(_, :nan, _), do: false
  defp numeric_compare(_, _, :nan), do: false
  defp numeric_compare("=", x, y), do: x == y
  defp numeric_compare("<", x, y), do: less?(x, y)
  defp numeric_compare(">", x, y), do: less?(y, x)
  defp numeric_compare("<=", x, y), do: not less?(y, x)
  defp numeric_compare(">=", x, y), do: not less?(x, y)

  defp less?(:infinity, _), do: false
  defp less?(_, :negative_infinity), do: false
  defp less?(:negative_infinity, _), do: true
  defp less?(_, :infinity), do: true
  defp less?(x, y), do: x < y

  # The evaluator supplies the context value for omitted arguments and
  # converts node-sets according to the target function's signature.
  @spec call(binary, [scalar], pos_integer) :: scalar
  def call(name, args, max) do
    result = apply_function(name, args, max)
    if is_binary(result), do: check_size(byte_size(result), max)
    result
  end

  defp apply_function("true", [], _), do: true
  defp apply_function("false", [], _), do: false
  defp apply_function("not", [x], _), do: not boolean(x)
  defp apply_function("boolean", [x], _), do: boolean(x)
  defp apply_function("number", [x], _), do: number(x)
  defp apply_function("string", [x], _), do: string(x)

  defp apply_function(name, [x], _) when name in ~w(floor ceiling round),
    do: Numbers.integral(name, number(x))

  defp apply_function("concat", args, max) do
    {strings, _} =
      Enum.map_reduce(args, 0, fn arg, size ->
        value = string(arg)
        total = size + byte_size(value)
        check_size(total, max)
        {value, total}
      end)

    IO.iodata_to_binary(strings)
  end

  defp apply_function("starts-with", [x, y], _), do: String.starts_with?(string(x), string(y))
  defp apply_function("contains", [x, y], _), do: String.contains?(string(x), string(y))

  defp apply_function(name, [x, y], _) when name in ~w(substring-before substring-after) do
    input = string(x)
    needle = string(y)
    found = if needle == "", do: {0, 0}, else: :binary.match(input, needle)

    case found do
      :nomatch -> ""
      {pos, _} when name == "substring-before" -> binary_part(input, 0, pos)
      {pos, len} -> binary_part(input, pos + len, byte_size(input) - pos - len)
    end
  end

  defp apply_function("substring", [value, start | rest], _) do
    first = Numbers.integral("round", number(start))

    stop =
      case rest do
        [] -> :infinity
        [length] -> arithmetic("+", first, Numbers.integral("round", number(length)))
      end

    substring(string(value), first, stop)
  end

  defp apply_function("string-length", [value], _), do: codepoints(string(value), 0)

  defp apply_function("normalize-space", [value], max),
    do: normalize(string(value), "", false, max)

  defp apply_function("translate", [value, from, to], max) do
    table = translation(string(from), string(to), %{})
    translate(string(value), table, "", max)
  end

  # XPath counts individual Unicode scalar values. Avoid expanding the
  # source to a list of code points for length and substring.
  defp codepoints("", count), do: count * 1.0
  defp codepoints(<<_::utf8, rest::binary>>, count), do: codepoints(rest, count + 1)

  defp substring(_, first, stop)
       when first in [:nan, :infinity] or stop in [:nan, :negative_infinity], do: ""

  defp substring(input, first, stop) do
    start = if first == :negative_infinity, do: 1, else: max(1, trunc(first))
    tail = skip(input, start - 1)

    if stop == :infinity do
      tail
    else
      rest = skip(tail, trunc(stop) - start)
      binary_part(tail, 0, byte_size(tail) - byte_size(rest))
    end
  end

  defp skip(s, n) when n <= 0, do: s
  defp skip("", _), do: ""
  defp skip(<<_::utf8, rest::binary>>, n), do: skip(rest, n - 1)

  defp normalize("", out, _, _), do: out

  defp normalize(<<c, rest::binary>>, out, _, max) when c in [9, 10, 13, 32],
    do: normalize(rest, out, out != "", max)

  defp normalize(<<c, rest::binary>>, out, space?, max) do
    check_size(byte_size(out) + if(space?, do: 2, else: 1), max)
    out = if space?, do: <<out::binary, 32, c>>, else: <<out::binary, c>>
    normalize(rest, out, false, max)
  end

  defp translation("", _, table), do: table

  defp translation(<<c::utf8, rest::binary>>, "", table),
    do: translation(rest, "", Map.put_new(table, c, nil))

  defp translation(<<c::utf8, rest::binary>>, <<r::utf8, tail::binary>>, table),
    do: translation(rest, tail, Map.put_new(table, c, r))

  defp translate("", _, out, _), do: out

  defp translate(<<c::utf8, rest::binary>>, table, out, max) do
    case Map.get(table, c, c) do
      nil ->
        translate(rest, table, out, max)

      cp ->
        check_size(byte_size(out) + byte_size(<<cp::utf8>>), max)
        translate(rest, table, <<out::binary, cp::utf8>>, max)
    end
  end

  defp check_size(actual, max) when actual > max do
    throw(
      {:xpath_error, :limit_exceeded, "XPath max_string_bytes exceeded",
       %{limit: :max_string_bytes, max: max, actual: actual}}
    )
  end

  defp check_size(_, _), do: :ok
end
