defmodule Formata.XML.XSLT.NumberTest do
  use ExUnit.Case, async: true
  alias Formata.XML.XSLT

  defp sheet(body) do
    """
    <xsl:stylesheet version="1.0" xmlns:xsl="http://www.w3.org/1999/XSL/Transform"
      xmlns:p="urn:p" exclude-result-prefixes="p">
      <xsl:output omit-xml-declaration="yes"/>
      <xsl:template match="/"><out>#{body}</out></xsl:template>
    </xsl:stylesheet>
    """
  end

  defp render(body, source \\ "<r/>") do
    assert {:ok, result} = XSLT.transform(source, sheet(body))
    result
  end

  test "single counts like-named siblings by expanded name in source order" do
    body = """
    <xsl:for-each select="r/*">
      <xsl:sort select="@n" data-type="number"/>
      <xsl:number/>:<xsl:number value="position()"/>;
    </xsl:for-each>
    """

    source = ~s(<r xmlns:p="urn:p" xmlns:a="urn:p"><a:i n="3"/><i n="2"/><p:i n="1"/></r>)
    assert render(String.replace(body, ";\n", ";"), source) == "<out>2:1;1:2;1:3;</out>"
  end

  test "multiple emits matching ancestors with inherited separators and subformats" do
    source = "<doc><chapter/><chapter><h/><h><h/></h></chapter></doc>"

    body = """
    <xsl:for-each select="//h">
      <xsl:number level="multiple" count="chapter | h" format="(A-01)"/>
      <xsl:number level="multiple" count="*" from="chapter" format="[1]"/>
    </xsl:for-each>
    """

    assert render(body, source) == "<out>(B-01)[1](B-02)[2](B-02-01)[2.1]</out>"
  end

  test "single can number the nearest matching ancestor and produce no value" do
    source = "<doc><h/><h><p/><section><p/></section></h></doc>"

    body = """
    <xsl:for-each select="//p"><xsl:number from="section" count="h" format="(1)"/></xsl:for-each>
    """

    assert render(body, source) == "<out>(2)</out>"
  end

  test "any uses document order and restarts after the nearest preceding boundary" do
    body = """
    <xsl:for-each select="//n"><xsl:number level="any" count="n[@ok]" from="start" format="01."/></xsl:for-each>
    """

    source = "<r><n/><a><n ok='1'/><n/><n ok='2'/></a><start/><n ok='3'/></r>"
    assert render(body, source) == "<out>00.01.01.02.01.</out>"
  end

  test "number patterns, preceding nodes and sibling ranks are scoped to the current document" do
    body = """
    <xsl:for-each select="/ | document('other.xml')">
      <xsl:number level="any" count="/" format="[1]"/>
      <xsl:for-each select="r/n">
        <xsl:number level="single" count="n" format="(1,"/>
        <xsl:number level="multiple" count="r | n" format="1.1,"/>
        <xsl:number level="any" count="n" from="reset" format="1)"/>
      </xsl:for-each>
    </xsl:for-each>
    """

    resolve = fn %{kind: :document, uri: "other.xml"} -> {:ok, "<r><n/><reset/><n/></r>"} end

    assert {:ok, "<out>[1](1,1.1,1)(2,1.2,2)[1](1,1.1,1)(2,1.2,1)</out>"} =
             XSLT.transform("<r><n/><n/></r>", sheet(body), document_resolver: resolve)
  end

  test "default node kinds distinguish PI targets, text, comments, and attributes" do
    body = """
    <xsl:for-each select="r/@* | r/node()"><xsl:number/></xsl:for-each>
    """

    source = "<r a='1' b='2'>text<![CDATA[x]]><?t a?><!--x--><?u b?><!--y--><?t c?>end</r>"
    assert render(body, source) == "<out>111111222</out>"
  end

  test "number value, rounding and AVT formats for decimal, alphabetic and Roman sequences" do
    body = """
    <xsl:variable name="style" select="'(A)'"/>
    <xsl:number value="26.5" format="{$style}"/>
    <xsl:number value="702" format="[a]"/>
    <xsl:number value="1994" format="I."/>
    <xsl:number value="49" format="i."/>
    <xsl:number value="7" format="0001"/>
    <xsl:number value="7" format="٠٠١"/>
    <xsl:number value="2" format="unsupported"/>
    """

    assert render(body) == "<out>(AA)[zz]MCMXCIV.xlix.0007٠٠٧2</out>"
  end

  test "grouping pads before inserting separators and ignores unpaired properties" do
    body = """
    <xsl:number value="1234567" grouping-size="{1+2}" grouping-separator="," format="00000001"/>
    <xsl:number value="1234" grouping-separator="," format="(1)"/>
    """

    assert render(body) == "<out>01,234,567(1234)</out>"
  end

  test "value recovery uses the unrounded XPath string below 0.5 and for non-finite numbers" do
    body = """
    <xsl:for-each select="r/n">
      <xsl:number value="." format="[001]"/><xsl:text>|</xsl:text>
    </xsl:for-each>
    <xsl:number value="1 div 0" format="(I)"/>
    <xsl:number value="-1 div 0" format="(I)"/>
    """

    source = "<r><n>-1.25</n><n>0</n><n>.49</n><n>.5</n><n>x</n></r>"
    assert render(body, source) == "<out>-1.25|0|0.49|[001]|NaN|Infinity-Infinity</out>"
  end

  test "invalid attributes, bodies and count patterns fail early" do
    for body <- [
          ~s(<xsl:number level="bad"/>),
          ~s(<xsl:number>oops</xsl:number>),
          ~s(<xsl:number count="1+2"/>),
          ~s(<xsl:number count="$x"/>),
          ~s(<xsl:number from="missing:x"/>),
          ~s(<xsl:number select="r"/>)
        ] do
      assert {:error, [_]} = XSLT.compile(sheet(body))
    end
  end

  test "repeated numbering stays bounded, reusing a stylesheet never reuses ranks" do
    body = """
    <xsl:for-each select="r/n"><xsl:number level="any" count="n" format="1."/></xsl:for-each>
    """

    assert {:ok, program} = XSLT.compile(sheet(body))
    source = "<r>" <> String.duplicate("<n/>", 1_000) <> "</r>"
    assert {:ok, result} = XSLT.transform(source, program, max_operations: 100_000)
    assert String.ends_with?(result, "999.1000.</out>")
    assert {:ok, "<out>1.2.</out>"} = XSLT.transform("<r><skip/><n/><n/></r>", program)

    assert {:ok, "<out>0.1.</out>"} =
             XSLT.transform(
               "<r><n/><n/></r>",
               sheet(String.replace(body, "count=\"n\"", "count=\"n[2]\""))
             )

    assert {:error, [%{code: :limit_exceeded}]} =
             XSLT.transform(source, program, max_operations: 100)

    assert {:error, [%{code: :limit_exceeded}]} =
             XSLT.transform("<r/>", sheet(~s(<xsl:number value="2" format="000001"/>)),
               max_string_bytes: 4
             )
  end
end
