defmodule Formata.XML.XSLT.DecimalFormatTest do
  use ExUnit.Case, async: true

  alias Formata.XML
  alias Formata.XML.XSLT

  defp sheet(expr, declarations \\ "") do
    """
    <xsl:stylesheet xmlns:xsl="http://www.w3.org/1999/XSL/Transform" version="1.0">
      #{declarations}
      <xsl:output method="text"/>
      <xsl:template match="/"><xsl:value-of select="#{expr}"/></xsl:template>
    </xsl:stylesheet>
    """
  end

  test "optional places, integer padding, grouping intervals and half-even rounding" do
    for {n, pattern, expected} <- [
          {"1234567", "#,##0,00.00", "1,23,45,67.00"},
          {"2392.14 * 36.58", "000,000.000000", "087,504.481200"},
          {"0.125", "0.00", "0.12"},
          {"0.375", "0.00", "0.38"},
          {"2.675", "0.00", "2.67"},
          {"2.5", "#", "2"},
          {"-3.5", "0", "-4"},
          {"999.999", "#,##0.00", "1,000.00"},
          {"0.2", "#.00", ".20"},
          {"0", ".##", ".0"},
          {"1", "0.", "1."},
          {"0.003", "#.##", "0"},
          {"1.2", "0.####################", "1.2"}
        ] do
      assert {:ok, ^expected} =
               XML.transform("<r/>", sheet("format-number(#{n}, '#{pattern}')"))
    end
  end

  test "negative subpatterns change only affixes, including for negative zero and infinity" do
    decl = ~s|<xsl:decimal-format minus-sign="−" infinity="∞" NaN="unknown"/>|

    for {n, pattern, expected} <- [
          {"-2", "000.00;(#)", "(002.00)"},
          {"-2", "000.00;#", "−002.00"},
          {"-0", "0", "−0"},
          {"-1 div 0", "0;(0)", "(∞)"},
          {"1 div 0", "x0!", "x∞!"},
          {"'bad'", "x0!", "unknown"},
          {"-0.125", "0.0%;(#)", "(12.5)"},
          {"0.4857", "###.###‰", "485.7‰"}
        ] do
      assert {:ok, ^expected} =
               XML.transform("<r/>", sheet("format-number(#{n}, '#{pattern}')", decl))
    end
  end

  test "localized characters, Unicode digits and dynamically selected names" do
    decl = """
    <xsl:decimal-format xmlns:p="urn:fmt" name="p:local" decimal-separator="٫"
      grouping-separator="٬" zero-digit="٠" digit="!" pattern-separator="|" percent="٪"/>
    <xsl:decimal-format name="local" minus-sign="_"/>
    """

    style =
      sheet("format-number(r, r/@pattern, r/@format)", decl)
      |> String.replace("<xsl:value-of ", ~s|<xsl:value-of xmlns:q="urn:fmt" |)

    assert {:ok, compiled} = XSLT.compile(style)

    xml = ~s(<r pattern="!٬!!٠٫٠٠٪|[٠٪]" format="q:local">-12.347</r>)
    assert {:ok, "[١٬٢٣٤٫٧٠٪]"} = XML.transform(xml, compiled)
    assert {:ok, "_2.4"} = XML.transform(~s|<r pattern="0.0" format="local">-2.4</r>|, compiled)

    assert {:error, [%{code: :unknown_decimal_format}]} =
             XML.transform(~s|<r pattern="0" format="none">1</r>|, compiled)

    assert {:error, [%{code: :unbound_prefix}]} =
             XML.transform(~s|<r pattern="0" format="p:local">1</r>|, compiled)
  end

  test "quoted literals, doubled quotes, scaled and literal percentages" do
    for {pattern, expected} <- [
          {"'sum #; '0.0' kg'", "sum #; 0.5 kg"},
          {"''0.0''", "'0.5'"},
          {"0.0'%'", "0.5%"},
          {"0.0%", "50.0%"},
          {"'it''s '0.0", "it's 0.5"}
        ] do
      assert {:ok, ^expected} =
               XML.transform(
                 ~s|<r pattern="#{pattern}"/>|,
                 sheet("format-number(0.5, r/@pattern)")
               )
    end
  end

  test "equal declarations use expanded names and defaults, conflicts span import ranks" do
    main =
      sheet("format-number(-1, '0', 'a:n')", """
        <xsl:import href="base.xsl"/>
        <xsl:decimal-format name="a:n" minus-sign="~" decimal-separator="."/>
      """)
      |> String.replace("<xsl:stylesheet ", ~s|<xsl:stylesheet xmlns:a="urn:a" |)

    base = sheet("1", ~s|<xsl:decimal-format xmlns:b="urn:a" name="b:n" minus-sign="~"/>|)
    assert {:ok, "~1"} = XML.transform("<r/>", main, resolver: fn _ -> {:ok, base} end)

    assert {:error, [%{code: :invalid_decimal_format}]} =
             XSLT.compile(main, resolver: fn _ -> {:ok, String.replace(base, "~", "_")} end)
  end

  test "bad declarations, ambiguous symbols, invalid patterns and XPath dialect" do
    for attrs <- [
          ~s(digit=""),
          ~s(minus-sign="ab"),
          ~s(decimal-separator=","),
          ~s(zero-digit="&#x10FFFF;"),
          ~s(percent="'")
        ] do
      assert {:error, [%{code: :invalid_decimal_format}]} =
               XSLT.compile(sheet("0", ~s|<xsl:decimal-format #{attrs}/>|))
    end

    assert {:error, [%{code: :invalid_stylesheet}]} =
             XSLT.compile(sheet("0", "<xsl:decimal-format>bad</xsl:decimal-format>"))

    assert {:ok, program} = XSLT.compile(sheet("format-number(1,r/@pattern)"))

    for bad <- [
          "",
          "none",
          "0.0.0",
          "0#",
          "0.#0",
          "0;0;0",
          "0%‰",
          "0,",
          "#.0,0",
          "'bad",
          "¤0",
          "0x#"
        ] do
      assert {:error, [%{code: :invalid_number_format}]} =
               XML.transform(~s|<r pattern="#{bad}"/>|, program)
    end

    assert {:error, [%{code: :unsupported_function}]} = XML.XPath.compile("format-number(1,'0')")
    assert {:error, [%{code: :invalid_arity}]} = XSLT.compile(sheet("format-number(1)"))
  end

  test "dynamic patterns, output strings and operations are bounded" do
    style = sheet("format-number(12345, r)")
    long = String.duplicate("0", 16_385)

    assert {:error, [%{code: :limit_exceeded, details: %{limit: :format_pattern_bytes}}]} =
             XML.transform("<r>#{long}</r>", style)

    assert {:error, [%{code: :limit_exceeded, details: %{limit: :max_operations}}]} =
             XML.transform("<r>#{String.duplicate("0", 500)}</r>", style, max_operations: 200)

    assert {:error, [%{code: :limit_exceeded, details: %{limit: :max_string_bytes}}]} =
             XML.transform("<r>0</r>", style, max_string_bytes: 4)
  end
end
