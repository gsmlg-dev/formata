defmodule Formata.XML.XSLT.DecimalFormat do
  @moduledoc false

  alias Formata.XML.Syntax
  alias Formata.XML.XPath.{Budget, Evaluator, Numbers}
  alias Formata.XML.XSLT.Expression
  import Formata.XML.XSLT, only: [fail: 2, fail: 3]

  @defaults %{
    "decimal-separator" => ".",
    "grouping-separator" => ",",
    "percent" => "%",
    "per-mille" => "‰",
    "zero-digit" => "0",
    "digit" => "#",
    "pattern-separator" => ";",
    "minus-sign" => "-",
    "NaN" => "NaN",
    "infinity" => "Infinity"
  }
  @limit 16_384

  # XSLT 1.0 §12.3 applies the equality check across all import ranks,
  # after expanding names and supplying the default symbol values.
  def compile(top) do
    for %{tag: "decimal-format", attrs: attrs, children: children, scope: scope} = node <- top,
        reduce: %{} do
      formats ->
        if children != [], do: fail(:invalid_stylesheet, "expected empty xsl:decimal-format")
        {name, attrs} = Map.pop(attrs, "name")
        key = if name, do: Expression.key(name, scope)
        attrs = if node.forward, do: Map.take(attrs, Map.keys(@defaults)), else: attrs
        values = Map.merge(@defaults, attrs)

        if map_size(values) != map_size(@defaults),
          do: fail(:unsupported_feature, "unknown xsl:decimal-format attribute")

        case Map.fetch(formats, key) do
          {:ok, ^values} -> formats
          {:ok, _} -> fail(:invalid_decimal_format, "conflicting decimal formats", %{name: key})
          :error -> Map.put(formats, key, validate(values))
        end
    end
    |> Map.put_new(nil, @defaults)
  end

  defp validate(values) do
    chars = Map.drop(values, ["NaN", "infinity"])

    unless Enum.all?(chars, fn {_, value} -> match?(<<_::utf8>>, value) end),
      do: fail(:invalid_decimal_format, "expected a single character for a decimal format symbol")

    symbols = ["'" | Map.values(Map.delete(chars, "minus-sign"))]

    if length(Enum.uniq(symbols)) != length(symbols),
      do: fail(:invalid_decimal_format, "expected distinct pattern symbols")

    <<zero::utf8>> = values["zero-digit"]

    unless Enum.all?(zero..(zero + 9), &Syntax.valid_char?/1),
      do: fail(:invalid_decimal_format, "decimal digits must be valid XML characters")

    values
  end

  def format(scope, [value, picture | name], ctx, state) do
    {n, state} = Evaluator.eval({:call, "number", [value]}, ctx, state)
    {pattern, state} = Evaluator.eval({:call, "string", [picture]}, ctx, state)

    {key, state} =
      case name do
        [] ->
          {nil, state}

        [arg] ->
          {raw, state} = Evaluator.eval({:call, "string", [arg]}, ctx, state)
          {Expression.key(raw, scope), state}
      end

    symbols =
      Map.get(state.program.decimal_formats, key) ||
        fail(:unknown_decimal_format, "undeclared decimal format", %{name: key})

    if byte_size(pattern) > @limit,
      do:
        fail(:limit_exceeded, "format-number pattern exceeds 16,384 bytes", %{
          limit: :format_pattern_bytes,
          max: @limit,
          actual: byte_size(pattern)
        })

    state = Budget.charge(state, byte_size(pattern))
    {positive, negative} = parse(pattern, symbols)
    parts = render(n, symbols, positive, negative)
    Budget.check(state, :max_string_bytes, IO.iodata_length(parts))
    result = IO.iodata_to_binary(parts)
    {result, Budget.string(state, result)}
  end

  defp invalid, do: fail(:invalid_number_format, "invalid format-number pattern")

  defp parse(pattern, symbols) do
    if String.contains?(pattern, "¤"), do: invalid()

    tokens = %{
      symbols["decimal-separator"] => :point,
      symbols["grouping-separator"] => :group,
      symbols["zero-digit"] => :zero,
      symbols["digit"] => :digit,
      symbols["pattern-separator"] => :separator,
      symbols["percent"] => {100, symbols["percent"]},
      symbols["per-mille"] => {1000, symbols["per-mille"]}
    }

    {left, right} = scan(pattern, tokens, false, []) |> Enum.split_while(&(&1 != :separator))
    positive = subpattern(left)

    negative =
      case right do
        [] -> nil
        [:separator | rest] -> subpattern(rest)
      end

    {positive, negative}
  end

  # Keep quoted literals distinct from pattern symbols, even when the
  # grouping character is a space or the affirmative and negative forms
  # are separated by a localized character.
  defp scan("", _, false, acc), do: Enum.reverse(acc)
  defp scan("", _, true, _), do: invalid()
  defp scan("''" <> rest, tokens, quote?, acc), do: scan(rest, tokens, quote?, ["'" | acc])
  defp scan("'" <> rest, tokens, quote?, acc), do: scan(rest, tokens, not quote?, acc)

  defp scan(<<c::utf8, rest::binary>>, tokens, quote?, acc) do
    char = <<c::utf8>>
    token = if quote?, do: char, else: Map.get(tokens, char, char)
    scan(rest, tokens, quote?, [token | acc])
  end

  defp subpattern(tokens) do
    {prefix, tokens} = Enum.split_while(tokens, &(not is_atom(&1)))
    {digits, suffix} = Enum.split_while(tokens, &(&1 in [:zero, :digit, :point, :group]))
    {prefix, scale} = affix(prefix, 1)
    {suffix, scale} = affix(suffix, scale)
    {whole, fraction} = Enum.split_while(digits, &(&1 != :point))
    {minimum, group} = integer(whole, 0, nil)

    {places, required} =
      case fraction do
        [] ->
          {0, 0}

        [:point | tail] ->
          {zeros, hashes} = Enum.split_while(tail, &(&1 == :zero))
          unless Enum.all?(hashes, &(&1 == :digit)), do: invalid()
          {length(tail), length(zeros)}
      end

    if whole == [] and places == 0, do: invalid()

    # An all-optional pattern still renders one digit. A leading decimal
    # point shifts that requirement to the fractional part.
    {minimum, required} =
      cond do
        minimum + required > 0 -> {minimum, required}
        whole == [] -> {0, 1}
        true -> {1, 0}
      end

    %{
      affixes: {prefix, suffix},
      scale: scale,
      group: group,
      minimum: minimum,
      places: places,
      required: required,
      point: fraction == [:point]
    }
  end

  defp affix(tokens, scale) do
    {parts, scale} =
      Enum.map_reduce(tokens, scale, fn
        {scale, symbol}, 1 -> {symbol, scale}
        literal, scale when is_binary(literal) -> {literal, scale}
        _, _ -> invalid()
      end)

    {IO.iodata_to_binary(parts), scale}
  end

  # Only the last grouping interval is significant, however many
  # separators the pattern contains. Optional digits precede zeros.
  defp integer([:group | _], _, 0), do: invalid()
  defp integer([:group | rest], zeros, _), do: integer(rest, zeros, 0)
  defp integer([:digit | _], zeros, _) when zeros > 0, do: invalid()

  defp integer([d | rest], zeros, group) do
    integer(rest, if(d == :zero, do: zeros + 1, else: zeros), if(group, do: group + 1))
  end

  defp integer([], _, 0), do: invalid()
  defp integer([], zeros, group), do: {zeros, group}

  defp render(:nan, symbols, _, _), do: symbols["NaN"]

  defp render(n, symbols, positive, negative) do
    n = Numbers.arithmetic("*", n, positive.scale)
    {prefix, suffix} = positive.affixes

    {prefix, suffix} =
      cond do
        n == :infinity or (is_float(n) and n >= 0 and n !== -0.0) -> {prefix, suffix}
        negative && negative.affixes != positive.affixes -> negative.affixes
        true -> {[symbols["minus-sign"], prefix], suffix}
      end

    number = if is_atom(n), do: symbols["infinity"], else: decimal(abs(n), positive, symbols)
    [prefix, number, suffix]
  end

  defp decimal(n, pattern, symbols) do
    <<zero::utf8>> = symbols["zero-digit"]
    {whole, fraction} = rounded(n, pattern.places)
    whole = if whole == "0" and pattern.minimum == 0, do: "", else: whole
    whole = String.pad_leading(whole, pattern.minimum, "0")
    fraction = String.pad_trailing(fraction, pattern.required, "0")
    point = if pattern.point or fraction != "", do: symbols["decimal-separator"], else: ""

    [
      digits(whole, zero, pattern.group, symbols["grouping-separator"], ""),
      point,
      digits(fraction, zero, nil, "", "")
    ]
  end

  defp digits("", _, _, _, acc), do: acc

  defp digits(<<d, rest::binary>>, zero, group, separator, acc) do
    acc = <<acc::binary, d - ?0 + zero::utf8>>

    acc =
      if group && rest != "" && rem(byte_size(rest), group) == 0,
        do: <<acc::binary, separator::binary>>,
        else: acc

    digits(rest, zero, group, separator, acc)
  end

  # Preserve the shortest round-tripping digits when no rounding is
  # needed. Otherwise round the actual binary value once, ties to even.
  # The exponent is bounded by the length of the finite XPath decimal,
  # even for a pattern with thousands of fractional placeholders.
  defp rounded(n, places) do
    case :binary.split(Numbers.string(n), ".") do
      [whole] ->
        {whole, ""}

      [whole, fraction] when byte_size(fraction) <= places ->
        {whole, fraction}

      _ ->
        {num, den} = Float.ratio(n)
        scaled = num * Integer.pow(10, places)
        q = div(scaled, den)
        twice = rem(scaled, den) * 2
        up = twice > den or (twice == den and rem(q, 2) == 1)

        digits =
          if(up, do: q + 1, else: q) |> Integer.to_string() |> String.pad_leading(places + 1, "0")

        size = byte_size(digits) - places
        <<whole::binary-size(^size), fraction::binary>> = digits
        {whole, String.trim_trailing(fraction, "0")}
    end
  end
end
