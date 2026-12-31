defmodule Formata.XML.XPath.Numbers do
  @moduledoc false

  # The BEAM does not represent IEEE 754 infinities and NaN as floats.
  # Keep them explicit and preserve the sign of finite zero through arithmetic.
  @type t :: float | :nan | :infinity | :negative_infinity
  defguardp infinity(x) when x in [:infinity, :negative_infinity]

  # For bignums the VM's mixed integer/float arithmetic can lose the low
  # bits that distinguish a midpoint from its next neighbour. Use the same
  # rounding path as a decimal literal, bounded to at most 309 digits.
  @exact Integer.pow(2, 53)
  @overflow Integer.pow(2, 1024) - Integer.pow(2, 970)
  @spec from_integer(integer) :: t()
  def from_integer(n) when n >= -@exact and n <= @exact, do: n * 1.0
  def from_integer(n) when n >= @overflow, do: :infinity
  def from_integer(n) when n <= -@overflow, do: :negative_infinity
  def from_integer(n) when n < 0, do: -from_integer(-n)
  def from_integer(n), do: finite(Integer.to_string(n), "0")

  @spec parse(binary) :: t()
  def parse(input) do
    case skip_space(input) do
      "-" <> digits -> negate(decimal(digits))
      digits -> decimal(digits)
    end
  end

  defp decimal(input) do
    {whole, rest} = digits(input)

    {fraction, rest} =
      case rest do
        "." <> tail -> digits(tail)
        _ -> {"", rest}
      end

    if (whole != "" or fraction != "") and skip_space(rest) == "",
      do: finite(skip_zero(whole), fraction),
      else: :nan
  end

  defp digits(input) do
    rest = skip_digits(input)
    {binary_part(input, 0, byte_size(input) - byte_size(rest)), rest}
  end

  defp skip_digits(<<c, tail::binary>>) when c in ?0..?9, do: skip_digits(tail)
  defp skip_digits(rest), do: rest
  defp skip_space(<<c, tail::binary>>) when c in [9, 10, 13, 32], do: skip_space(tail)
  defp skip_space(rest), do: rest
  defp skip_zero("0" <> rest), do: skip_zero(rest)
  defp skip_zero(rest), do: rest

  # Even the midpoint between zero and the smallest subnormal (2^-1075)
  # terminates by decimal place 1075. Beyond it, only a nonzero tail can
  # affect rounding. Keep a sticky digit and bound the VM decimal conversion.
  defp finite(whole, _) when byte_size(whole) > 309, do: :infinity
  defp finite("", fraction), do: finite("0", fraction)
  defp finite(whole, ""), do: finite(whole, "0")

  defp finite(whole, fraction) do
    digits =
      case fraction do
        <<head::binary-size(1075), rest::binary>> ->
          if skip_zero(rest) == "", do: head, else: head <> "1"

        short ->
          short
      end

    :erlang.binary_to_float(whole <> "." <> digits)
  rescue
    # Lexical validity was checked before reaching the conversion.
    ArgumentError -> :infinity
  end

  @spec string(t()) :: binary
  def string(:nan), do: "NaN"
  def string(:infinity), do: "Infinity"
  def string(:negative_infinity), do: "-Infinity"
  def string(value) when value == trunc(value), do: Integer.to_string(trunc(value))
  def string(value) when value < 0, do: "-" <> string(-value)

  def string(value) do
    # XPath numbers never use scientific notation.
    case :binary.split(:erlang.float_to_binary(value, [:short]), "e") do
      [plain] ->
        plain

      [mantissa, exponent] ->
        [whole, fraction] = :binary.split(mantissa, ".")
        pos = byte_size(whole) + String.to_integer(exponent)
        digits = whole <> String.trim_trailing(fraction, "0")

        if pos <= 0 do
          "0." <> String.duplicate("0", -pos) <> digits
        else
          <<left::binary-size(^pos), right::binary>> = digits
          left <> "." <> right
        end
    end
  end

  @spec negate(t()) :: t()
  def negate(:nan), do: :nan
  def negate(:infinity), do: :negative_infinity
  def negate(:negative_infinity), do: :infinity
  def negate(n), do: -n

  @spec arithmetic(binary, t(), t()) :: t()
  def arithmetic(_, :nan, _), do: :nan
  def arithmetic(_, _, :nan), do: :nan
  def arithmetic("-", x, y), do: arithmetic("+", x, negate(y))
  def arithmetic("+", x, y) when infinity(x) and infinity(y) and x != y, do: :nan
  def arithmetic("+", x, _) when infinity(x), do: x
  def arithmetic("+", _, y) when infinity(y), do: y

  def arithmetic("+", x, y) do
    x + y
  rescue
    ArithmeticError -> if x < 0, do: :negative_infinity, else: :infinity
  end

  def arithmetic("*", x, y) when (infinity(x) and y == 0) or (infinity(y) and x == 0), do: :nan
  def arithmetic("*", x, y) when infinity(x) or infinity(y), do: signed_infinity(x, y)

  def arithmetic("*", x, y) do
    x * y
  rescue
    ArithmeticError -> signed_infinity(x, y)
  end

  def arithmetic("div", x, y) when (x == 0 and y == 0) or (infinity(x) and infinity(y)), do: :nan
  def arithmetic("div", x, y) when y == 0 or infinity(x), do: signed_infinity(x, y)

  def arithmetic("div", x, y) when infinity(y),
    do: if(negative?(x) != negative?(y), do: -0.0, else: 0.0)

  def arithmetic("div", x, y) do
    x / y
  rescue
    ArithmeticError -> signed_infinity(x, y)
  end

  def arithmetic("mod", x, y) when infinity(x) or y == 0, do: :nan
  def arithmetic("mod", x, y) when infinity(y), do: x
  def arithmetic("mod", x, y), do: :math.fmod(x, y)

  defp signed_infinity(x, y),
    do: if(negative?(x) != negative?(y), do: :negative_infinity, else: :infinity)

  defp negative?(:negative_infinity), do: true
  defp negative?(:infinity), do: false
  defp negative?(value), do: value < 0 or value === -0.0

  @spec integral(binary, t()) :: t()
  def integral(_, n) when infinity(n) or n == :nan or n == 0, do: n
  def integral("ceiling", n), do: :math.ceil(n)
  def integral("floor", n), do: :math.floor(n)
  def integral("round", n) when n >= -0.5 and n < 0, do: -0.0

  def integral("round", n) do
    # XPath breaks ties towards positive infinity, even for negative numbers.
    lower = :math.floor(n)
    if n - lower >= 0.5, do: lower + 1.0, else: lower
  end
end
