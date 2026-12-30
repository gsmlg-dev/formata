defmodule Formata.Schema.XMLSchema.Simple.Calendar do
  @moduledoc false

  # The XML Schema 1.0 calendar has no year zero. Use signed Gregorian
  # days, since Elixir's ISO dates support a narrower range of years.
  # Keep fractional seconds as canonical digit strings, at any precision.
  @date ~r/\A(-?[0-9]{4,})-([0-9]{2})-([0-9]{2})\z/
  @time ~r/\A([0-9]{2}):([0-9]{2}):([0-9]{2})(?:\.([0-9]+))?\z/
  @day 86_400
  @offset 14 * 3600

  @duration ~r/\A(-?)P(?:([0-9]+)Y)?(?:([0-9]+)M)?(?:([0-9]+)D)?(?:T(?:([0-9]+)H)?(?:([0-9]+)M)?(?:([0-9]+)(?:\.([0-9]+))?S)?)?\z/
  @anchors [{1696, 9}, {1697, 2}, {1903, 3}, {1903, 7}]

  def parse("duration", s) do
    if String.ends_with?(s, ["P", "T"]) do
      :error
    else
      case Regex.run(@duration, s, capture: [1, 2, 3, 4, 5, 6, 7, 8]) do
        [sign, y, m, d, h, minutes, seconds, f] ->
          parts = Enum.map([y, m, d, h, minutes, seconds], &String.trim_leading(&1, "0"))

          if Enum.any?(parts, &(byte_size(&1) > 18)) do
            {:error, :limit_exceeded, "XSD duration component exceeds 18 integer digits"}
          else
            [y, m, d, h, minutes, seconds] =
              Enum.map(parts, fn
                "" -> 0
                digits -> String.to_integer(digits)
              end)

            months = 12 * y + m
            seconds = d * @day + h * 3600 + minutes * 60 + seconds
            fraction = String.trim_trailing(f, "0")
            {:ok, duration(sign, months, seconds, fraction)}
          end

        _ ->
          :error
      end
    end
  end

  def parse(kind, input) do
    with {body, offset} <- timezone(input),
         {:ok, seconds, fraction} <- instant(kind, body) do
      # Compare xs:time values on the same reference date (XSD 1.0
      # Part 2 §3.2.8). Normalize local midnight before applying the
      # offset so the UTC instant may fall on the preceding or next day.
      local = if kind == "time" and seconds == @day, do: 0, else: seconds
      ticks = local - (offset || 0)
      {:ok, {:calendar, kind, offset != nil, ticks, fraction}}
    end
  end

  defp duration("", months, s, f), do: {:duration, months, s, f}
  defp duration("-", months, s, ""), do: {:duration, -months, -s, ""}

  defp duration("-", months, s, f) do
    # Represent -1.2 as -2 plus 0.8. The last digit is always nonzero.
    n = byte_size(f) - 1
    <<head::binary-size(^n), last>> = f
    digits = for <<c <- head>>, into: "", do: <<?9 + ?0 - c>>
    {:duration, -months, -s - 1, <<digits::binary, ?9 + ?0 + 1 - last>>}
  end

  # XML Schema 1.0 Part 2 §3.2.6.2. Month lengths vary, so all four
  # prescribed anchor dates must agree for a duration comparison to hold.
  def compare({:duration, _, _, _} = a, b) do
    orders =
      for anchor <- @anchors do
        x = add_duration(anchor, a)
        y = add_duration(anchor, b)

        cond do
          x < y -> :lt
          x > y -> :gt
          true -> :eq
        end
      end

    case Enum.uniq(orders) do
      [order] -> order
      _ -> :unordered
    end
  end

  # The relation is partial. When only one value has a zone, a strict
  # comparison must hold for every legal offset of the unzoned value.
  def compare({:calendar, _, zone_a, a, f}, {:calendar, _, zone_b, b, g}) do
    margin = if zone_a == zone_b, do: 0, else: @offset

    cond do
      {a + margin, f} < {b, g} -> :lt
      {a - margin, f} > {b, g} -> :gt
      margin == 0 -> :eq
      true -> :unordered
    end
  end

  defp add_duration({y, m}, {:duration, months, s, f}) do
    offset = m - 1 + months
    year = y + Integer.floor_div(offset, 12)
    year = if year <= 0, do: year - 1, else: year
    {:ok, days} = day_number(year, Integer.mod(offset, 12) + 1, 1)
    {days * @day + s, f}
  end

  defp timezone(input) do
    n = byte_size(input)
    prefix = n - 6

    case input do
      <<body::binary-size(^prefix), sign, h1, h2, ?:, m1, m2>>
      when sign in [?-, ?+] and h1 in ?0..?9 and h2 in ?0..?9 and m1 in ?0..?9 and m2 in ?0..?9 ->
        h = 10 * (h1 - ?0) + h2 - ?0
        m = 10 * (m1 - ?0) + m2 - ?0

        if (h < 14 and m < 60) or (h == 14 and m == 0),
          do: {body, (h * 3600 + m * 60) * if(sign == ?-, do: -1, else: 1)},
          else: :error

      _ ->
        if String.ends_with?(input, "Z"),
          do: {binary_part(input, 0, n - 1), 0},
          else: {input, nil}
    end
  end

  defp instant("time", s), do: clock(s)

  defp instant("dateTime", s) do
    case :binary.split(s, "T") do
      [d, t] ->
        with {:ok, days} <- date(d),
             {:ok, seconds, fraction} <- clock(t),
             do: {:ok, days * @day + seconds, fraction}

      _ ->
        :error
    end
  end

  defp instant(kind, s) do
    # Supply identical missing fields on both sides of a comparison. The
    # anchor year is a leap year so that --02-29 is representable.
    value =
      case {kind, s} do
        {"date", _} -> s
        {"gYearMonth", _} -> s <> "-01"
        {"gYear", _} -> s <> "-01-01"
        {"gMonthDay", "--" <> md} -> "2000-" <> md
        {"gMonth", "--" <> month} -> "2000-" <> month <> "-01"
        {"gDay", "---" <> day} -> "2000-01-" <> day
        _ -> ""
      end

    with {:ok, days} <- date(value), do: {:ok, days * @day, ""}
  end

  defp clock(s) do
    case Regex.run(@time, s, capture: :all_but_first) do
      [h, m, s] -> clock(h, m, s, "")
      [h, m, s, f] -> clock(h, m, s, String.trim_trailing(f, "0"))
      _ -> :error
    end
  end

  defp clock("24", "00", "00", ""), do: {:ok, @day, ""}

  defp clock(h, m, s, f) when h <= "23" and m <= "59" and s <= "59",
    do: {:ok, String.to_integer(h) * 3600 + String.to_integer(m) * 60 + String.to_integer(s), f}

  defp clock(_, _, _, _), do: :error

  defp date(s) do
    case Regex.run(@date, s, capture: :all_but_first) do
      [year, month, day] ->
        digits =
          case year do
            "-" <> d -> d
            d -> d
          end

        cond do
          digits == "0000" or (byte_size(digits) > 4 and String.starts_with?(digits, "0")) ->
            :error

          byte_size(digits) > 18 ->
            {:error, :limit_exceeded, "XSD year exceeds 18 digits"}

          true ->
            day_number(String.to_integer(year), String.to_integer(month), String.to_integer(day))
        end

      _ ->
        :error
    end
  end

  defp day_number(year, month, day) when month in 1..12 and day >= 1 do
    leap = rem(year, 4) == 0 and (rem(year, 100) != 0 or rem(year, 400) == 0)
    lengths = [31, if(leap, do: 29, else: 28), 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]

    if day <= Enum.at(lengths, month - 1) do
      # div/2 truncates towards zero. For negative years, include the
      # entire year when counting backwards from 0001-01-01.
      y = if year > 0, do: year - 1, else: year
      jan = y * 365 + div(y, 4) - div(y, 100) + div(y, 400)
      {:ok, jan + Enum.sum(Enum.take(lengths, month - 1)) + day - 1}
    else
      :error
    end
  end

  defp day_number(_, _, _), do: :error
end
