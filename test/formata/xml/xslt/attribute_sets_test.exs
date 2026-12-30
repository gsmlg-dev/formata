defmodule Formata.XML.XSLT.AttributeSetsTest do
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

  test "named sets merge in declaration order before literal and computed attributes" do
    style =
      sheet("""
      <xsl:template match="/">
        <out xsl:use-attribute-sets="first second" color="yellow">
          <xsl:attribute name="n">3</xsl:attribute>
        </out>
      </xsl:template>
      <xsl:attribute-set name="first">
        <xsl:attribute name="color">blue</xsl:attribute>
        <xsl:attribute name="n">1</xsl:attribute>
        <xsl:attribute name="bold">no</xsl:attribute>
      </xsl:attribute-set>
      <xsl:attribute-set name="first">
        <xsl:attribute name="bold">yes</xsl:attribute>
        <xsl:attribute name="font">a</xsl:attribute>
      </xsl:attribute-set>
      <xsl:attribute-set name="second">
        <xsl:attribute name="color">red</xsl:attribute>
        <xsl:attribute name="font">b</xsl:attribute>
      </xsl:attribute-set>
      """)

    assert {:ok, ~s(<out color="yellow" n="3" bold="yes" font="b"/>)} =
             XSLT.transform("<r/>", style)
  end

  test "nested sets use global bindings, the current node, and call-site position" do
    style =
      sheet("""
      <xsl:param name="v" select="'global'"/>
      <xsl:attribute-set name="base">
        <xsl:attribute name="attr"><xsl:value-of select="$v"/></xsl:attribute>
      </xsl:attribute-set>
      <xsl:attribute-set name="combined" use-attribute-sets="base">
        <xsl:attribute name="num"><xsl:value-of select="concat(position(), @id)"/></xsl:attribute>
      </xsl:attribute-set>
      <xsl:template match="/">
        <xsl:variable name="v" select="'local'"/>
        <out><xsl:for-each select="r/i"><xsl:element name="n" use-attribute-sets="combined"/></xsl:for-each></out>
      </xsl:template>
      """)

    source = ~s(<r><i id="a"/><i id="b"/></r>)

    assert {:ok, ~s(<out><n attr="global" num="1a"/><n attr="global" num="2b"/></out>)} =
             XSLT.transform(source, style)
  end

  test "copy uses expanded set names only on element nodes" do
    style =
      sheet("""
      <xsl:attribute-set name="a:s" xmlns:a="urn:s">
        <xsl:attribute name="ok">yes</xsl:attribute>
      </xsl:attribute-set>
      <xsl:template match="/">
        <xsl:copy use-attribute-sets="b:s" xmlns:b="urn:s"><xsl:apply-templates/></xsl:copy>
      </xsl:template>
      <xsl:template match="r">
        <xsl:copy use-attribute-sets="b:s" xmlns:b="urn:s"><xsl:copy-of select="node()"/></xsl:copy>
      </xsl:template>
      """)

    assert {:ok, ~s(<r ok="yes">a</r>)} = XSLT.transform("<r>a</r>", style)
  end

  test "later import precedence wins without replacing unrelated attributes" do
    base =
      sheet("""
      <xsl:attribute-set name="s"><xsl:attribute name="x">A</xsl:attribute>
        <xsl:attribute name="y">B</xsl:attribute></xsl:attribute-set>
      """)

    main =
      sheet("""
      <xsl:attribute-set name="s"><xsl:attribute name="x">C</xsl:attribute></xsl:attribute-set>
      <xsl:template match="/"><r xsl:use-attribute-sets="s"/></xsl:template>
      """)
      |> String.replace("<xsl:output", ~s(<xsl:import href="base.xsl"/><xsl:output))

    assert {:ok, ~s(<r x="C" y="B"/>)} =
             XSLT.transform("<r/>", main, resolver: fn _ -> {:ok, base} end)
  end

  test "invalid children and unresolved, unbound and circular references fail statically" do
    for body <- [
          ~s(<xsl:attribute-set/>),
          ~s(<xsl:attribute-set name="x"><a/></xsl:attribute-set>),
          ~s(<xsl:attribute-set name="x" use-attribute-sets="unknown"/>),
          ~s(<xsl:attribute-set name="x" use-attribute-sets="a:p"/>),
          ~s(<xsl:attribute-set name="x" use-attribute-sets="x"/>),
          ~s(<xsl:attribute-set name="x" use-attribute-sets="y"/><xsl:attribute-set name="y" use-attribute-sets="x"/>),
          ~s(<xsl:template match="/"><out xsl:use-attribute-sets="unknown"/></xsl:template>)
        ] do
      assert {:error, [_]} = XSLT.compile(sheet(body))
    end
  end

  test "a diamond with no emitted attributes still consumes the operation budget" do
    defs =
      for i <- 1..20 do
        ~s(<xsl:attribute-set name="a#{i}" use-attribute-sets="a#{i - 1} a#{i - 1}"/>)
      end

    style =
      sheet("""
        <xsl:attribute-set name="a0"/>
        #{defs}
        <xsl:template match="/"><out xsl:use-attribute-sets="a20"/></xsl:template>
      """)

    assert {:ok, program} = XSLT.compile(style)

    assert {:error, [%{code: :limit_exceeded}]} =
             XSLT.transform("<r/>", program, max_operations: 300)
  end
end
