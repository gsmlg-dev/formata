defmodule Formata.XML.XSLT.RegressionTest do
  use ExUnit.Case, async: true

  alias Formata.XML.XSLT

  defp sheet(body) do
    """
    <xsl:stylesheet version="1.0" xmlns:xsl="http://www.w3.org/1999/XSL/Transform">
      <xsl:output omit-xml-declaration="yes"/>
      #{body}
    </xsl:stylesheet>
    """
  end

  test "globals referenced in a named template are evaluated in the document context" do
    style =
      sheet("""
        <xsl:variable name="a"><xsl:call-template name="emit"/></xsl:variable>
        <xsl:variable name="z" select="r/@id"/>
        <xsl:template name="emit">
          <xsl:for-each select="r/i"><xsl:value-of select="$z"/></xsl:for-each>
        </xsl:template>
        <xsl:template match="/"><out><xsl:value-of select="$a"/></out></xsl:template>
      """)

    assert {:ok, "<out>XX</out>"} = XSLT.transform(~s(<r id="X"><i/><i/></r>), style)
  end

  test "globals reached by dynamic template dispatch retain fragment nodes and parameter overrides" do
    style =
      sheet("""
        <xsl:variable name="a"><xsl:apply-templates select="r/i" mode="m"/></xsl:variable>
        <xsl:variable name="z"><v label="{$zz}"/></xsl:variable>
        <xsl:param name="zz" select="'default'"/>
        <xsl:template match="i" mode="m"><xsl:copy-of select="$z"/></xsl:template>
        <xsl:template match="/"><out><xsl:copy-of select="$a"/></out></xsl:template>
      """)

    assert {:ok, program} = XSLT.compile(style)

    assert {:ok, ~s(<out><v label="user"/></out>)} =
             XSLT.transform("<r><i/></r>", program, params: %{"zz" => "user"})

    assert {:ok, ~s(<out><v label="default"/></out>)} = XSLT.transform("<r><i/></r>", program)
  end

  test "global cycles across calls return a diagnostic, unused branches never force a lookup" do
    style =
      sheet("""
        <xsl:variable name="a"><xsl:call-template name="emit"/></xsl:variable>
        <xsl:template name="emit"><xsl:if test="r/bad"><xsl:value-of select="$a"/></xsl:if></xsl:template>
        <xsl:template match="/"><out/></xsl:template>
      """)

    assert {:error, [%{code: :variable_cycle}]} = XSLT.transform("<r><bad/></r>", style)
    assert {:ok, "<out/>"} = XSLT.transform("<r/>", style)
  end

  test "text string budget covers literal, copied and adjacent instruction results" do
    for text <- [
          "1234",
          "<xsl:text>ab</xsl:text><xsl:text>cd</xsl:text>",
          "a<xsl:value-of select=\"'abc'\"/>",
          ~s(<xsl:copy-of select="r/@id"/>)
        ] do
      style = sheet(~s(<xsl:template match="/"><out>#{text}</out></xsl:template>))

      assert {:error, [%{code: :limit_exceeded, details: %{limit: :max_string_bytes}}]} =
               XSLT.transform(~s(<r id="1234"/>), style, max_string_bytes: 3)
    end

    style = sheet(~s(<xsl:template match="/"><out>abc<i/>def</out></xsl:template>))
    assert {:ok, "<out>abc<i/>def</out>"} = XSLT.transform("<r/>", style, max_string_bytes: 3)
  end

  test "pattern grammar distinguishes grouped paths from node tests and nested predicates" do
    for pattern <- [
          "(r)",
          "a | (b)",
          "descendant-or-self::node()/r",
          "r/descendant-or-self::node()/i"
        ] do
      style = sheet(~s(<xsl:template match="#{pattern}"><out/></xsl:template>))
      assert {:error, [%{code: :invalid_pattern}]} = XSLT.compile(style)
    end

    style =
      sheet("""
        <xsl:template match="r//i[(descendant-or-self::node())]"><out/></xsl:template>
        <xsl:template match="comment() | processing-instruction('pi')"/>
      """)

    assert {:ok, "<out/>"} = XSLT.transform("<r><i/></r>", style)
  end

  test "unprefixed xmlns is forbidden regardless of computed namespace" do
    style =
      sheet("""
        <xsl:template match="/"><out>
          <xsl:attribute name="{r/@key}" namespace="urn:x">a</xsl:attribute>
        </out></xsl:template>
      """)

    assert {:error, [%{code: :invalid_name}]} = XSLT.transform(~s(<r key="xmlns"/>), style)
  end

  test "computed names in the XML namespace always use the reserved prefix" do
    style =
      sheet("""
        <xsl:template match="/">
          <xsl:element name="lang" namespace="http://www.w3.org/XML/1998/namespace"/>
        </xsl:template>
      """)

    assert {:ok, "<xml:lang/>"} = XSLT.transform("<r/>", style)
  end

  test "invalid parameter URI keys are rejected before execution" do
    style = sheet(~s(<xsl:template match="/"><out/></xsl:template>))

    for uri <- [<<255>>, <<0>>, "urn:bad uri"] do
      assert {:error, [%{code: :invalid_option}]} =
               XSLT.transform("<r/>", style, params: %{{uri, "name"} => 1})
    end
  end

  test "invalid temporary comments and processing instructions fail before serialization" do
    for node <- [
          ~s(<xsl:comment>bad--comment</xsl:comment>),
          ~s(<xsl:processing-instruction name="XmL">bad</xsl:processing-instruction>)
        ] do
      style =
        sheet("""
          <xsl:template match="/">
            <xsl:variable name="unused">#{node}</xsl:variable>
            <out/>
          </xsl:template>
        """)

      assert {:error, [%{code: :invalid_result}]} = XSLT.transform("<r/>", style)
    end
  end

  test "default namespace resets on prefixed elements survive copying and literal output" do
    xml = ~s(<r xmlns="urn:r"><p:b xmlns="" xmlns:p="urn:p" type="Foo"/></r>)

    for style <- [
          sheet(~s(<xsl:template match="/"><xsl:copy-of select="/"/></xsl:template>)),
          sheet(~s(<xsl:template match="/">#{xml}</xsl:template>)),
          sheet(
            ~s[<xsl:template match="node()|@*"><xsl:copy><xsl:apply-templates select="node()|@*"/></xsl:copy></xsl:template>]
          )
        ] do
      assert {:ok, ^xml} = XSLT.transform(xml, style)
    end
  end
end
