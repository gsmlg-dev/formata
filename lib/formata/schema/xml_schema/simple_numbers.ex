defmodule Formata.Schema.XMLSchema.Simple.Numbers do
  @moduledoc false

  # These bounds are compiled once. Even xs:unsignedLong is exact.
  @bounds %{
    "integer" => {nil, nil},
    "positiveInteger" => {1, nil},
    "negativeInteger" => {nil, -1},
    "nonPositiveInteger" => {nil, 0},
    "nonNegativeInteger" => {0, nil},
    "long" => {-9_223_372_036_854_775_808, 9_223_372_036_854_775_807},
    "int" => {-2_147_483_648, 2_147_483_647},
    "short" => {-32_768, 32_767},
    "byte" => {-128, 127},
    "unsignedLong" => {0, 18_446_744_073_709_551_615},
    "unsignedInt" => {0, 4_294_967_295},
    "unsignedShort" => {0, 65_535},
    "unsignedByte" => {0, 255}
  }

  def integer?(name), do: is_map_key(@bounds, name)

  def bounds(name) do
    {min, max} = Map.fetch!(@bounds, name)
    {bound(min), bound(max)}
  end

  defp bound(nil), do: nil

  defp bound(n) do
    {:ok, decimal} = decimal(Integer.to_string(n), true)
    {decimal, :inclusive}
  end

  # Canonical integer and fractional parts allow linear-time comparisons
  # without converting arbitrary input to big integers or losing precision.
  def decimal(input, integer?) do
    {sign, digits} = sign(input)

    case :binary.split(digits, ".") do
      [whole] -> decimal(sign, whole, "")
      [whole, fraction] when not integer? -> decimal(sign, whole, fraction)
      _ -> :error
    end
  end

  defp sign("-" <> digits), do: {-1, digits}
  defp sign("+" <> digits), do: {1, digits}
  defp sign(digits), do: {1, digits}

  defp decimal(sign, whole, fraction) do
    if (whole != "" or fraction != "") and digits?(whole) and digits?(fraction) do
      whole = trim_leading(whole)
      fraction = String.trim_trailing(fraction, "0")
      sign = if whole == "" and fraction == "", do: 1, else: sign
      {:ok, {:decimal, sign, whole, fraction}}
    else
      :error
    end
  end

  # Decimal strings are ASCII. Do not use Unicode digit classes.
  defp digits?(""), do: true
  defp digits?(<<c, tail::binary>>) when c in ?0..?9, do: digits?(tail)
  defp digits?(_), do: false
  defp trim_leading("0" <> rest), do: trim_leading(rest)
  defp trim_leading(rest), do: rest

  def compare({:decimal, s, i, f}, {:decimal, t, j, g}) do
    a = {byte_size(i), i, f}
    b = {byte_size(j), j, g}

    cond do
      s != t -> order(s, t)
      s == -1 -> order(b, a)
      true -> order(a, b)
    end
  end

  def compare({:ieee, _, x}, {:ieee, _, y}) when x == :nan or y == :nan, do: :unordered
  def compare({:ieee, _, x}, {:ieee, _, y}), do: order(sort_key(x), sort_key(y))
  defp sort_key(:positive_infinity), do: {1, 0}
  defp sort_key(:negative_infinity), do: {-1, 0}
  defp sort_key(n), do: {0, n}

  defp order(a, b) when a < b, do: :lt
  defp order(a, b) when a > b, do: :gt
  defp order(_, _), do: :eq

  def ieee(name, "NaN"), do: {:ok, {:ieee, name, :nan}}
  def ieee(name, "INF"), do: {:ok, {:ieee, name, :positive_infinity}}
  def ieee(name, "-INF"), do: {:ok, {:ieee, name, :negative_infinity}}

  def ieee(_, s) when byte_size(s) > 4096,
    do: {:error, :limit_exceeded, "XSD floating-point literal exceeds 4096 bytes"}

  def ieee(name, s) do
    case :binary.split(s, ["e", "E"]) do
      [mantissa] -> ieee(name, mantissa, "0")
      [mantissa, exp] -> ieee(name, mantissa, exp)
    end
  end

  defp ieee(name, mantissa, exp) do
    {power_sign, power} = sign(exp)

    with true <- power != "" and digits?(power),
         {:ok, {:decimal, direction, whole, fraction}} <- decimal(mantissa, false) do
      # Larger exponents dominate every permitted mantissa, including
      # subnormal values. Avoid unbounded exponent conversion.
      power = trim_leading(power)

      e =
        cond do
          power == "" -> 0
          byte_size(power) > 4 -> 10000
          true -> String.to_integer(power)
        end

      value = finite(name, whole, fraction, power_sign * e)

      value =
        case {direction, value} do
          {-1, :positive_infinity} -> :negative_infinity
          {_, :positive_infinity} -> :positive_infinity
          {_, n} when n == 0 -> 0
          {sign, n} -> n * sign
        end

      {:ok, {:ieee, name, value}}
    else
      _ -> :error
    end
  end

  defp finite(_, "", "", _), do: 0

  # Round directly from an exact ratio. Rounding through binary64 first
  # can put a value on the wrong side of a binary32 midpoint. The unsigned
  # IEEE bit pattern is an ordered magnitude key, including subnormals.
  defp finite(name, whole, fraction, e) do
    digits = trim_leading(whole <> fraction)
    power = e - byte_size(fraction)
    places = byte_size(digits) + power

    cond do
      places > 309 ->
        :positive_infinity

      places < -323 ->
        0

      true ->
        n = String.to_integer(digits) * Integer.pow(10, max(power, 0))
        d = Integer.pow(10, max(-power, 0))
        if name == "float", do: round_ratio(n, d, 23, 127), else: round_ratio(n, d, 52, 1023)
    end
  end

  defp round_ratio(n, d, bits, bias) do
    k = bit_length(n) - bit_length(d)
    k = if scale(n, -k) < scale(d, k), do: k - 1, else: k
    k = max(k, 1 - bias)
    numerator = scale(n, bits - k)
    denominator = scale(d, k - bits)
    mantissa = div(numerator, denominator)
    excess = 2 * rem(numerator, denominator) - denominator
    up = excess > 0 or (excess == 0 and rem(mantissa, 2) == 1)
    one = Integer.pow(2, bits)
    magnitude = (k + bias - 1) * one + mantissa + if(up, do: 1, else: 0)
    if magnitude >= (2 * bias + 1) * one, do: :positive_infinity, else: magnitude
  end

  defp scale(n, k) when k > 0, do: Bitwise.bsl(n, k)
  defp scale(n, _), do: n

  defp bit_length(n) do
    <<first, tail::binary>> = :binary.encode_unsigned(n)
    byte_size(tail) * 8 + high_bits(first)
  end

  defp high_bits(0), do: 0
  defp high_bits(n), do: 1 + high_bits(div(n, 2))
end
