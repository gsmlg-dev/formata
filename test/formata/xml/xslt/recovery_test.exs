defmodule Formata.XML.XSLT.RecoveryTest do
  use ExUnit.Case, async: true
  alias Formata.XML.XSLT

  defp sheet(body, top \\ "") do
    """
    <xsl:stylesheet xmlns:xsl="http://www.w3.org/1999/XSL/Transform" version="1.0">
      <xsl:output omit-xml-declaration="yes"/>
      #{top}
      <xsl:template match="/">#{body}</xsl:template>
    </xsl:stylesheet>
    """
  end

  test "an invalid computed wrapper loses its own attributes but retains children and scope" do
    style =
      sheet("""
      <out xmlns="urn:outer">
        <xsl:element name="{r/@name}" xmlns="urn:inner">
          <xsl:attribute name="stray">skip</xsl:attribute>
          <xsl:element name=":invalid">
            <xsl:copy-of select="r/@*"/>
            <kept i="yes"/>
          </xsl:element>
        </xsl:element>
        <after/>
      </out>
      """)

    for {name, error} <- [
          {"bad name", :invalid_name},
          {"unbound:x", :unbound_prefix},
          {"", :invalid_name}
        ] do
      input = ~s(<r name="#{name}"/>)
      assert {:error, [%{code: ^error}]} = XSLT.transform(input, style)

      assert {:ok, ~s(<out xmlns="urn:outer"><kept xmlns="urn:inner" i="yes"/><after/></out>)} =
               XSLT.transform(input, style, compatibility: :xalan)
    end
  end

  test "skipping a wrapper restores the enclosing attribute target and preserves text budgets" do
    style =
      sheet(
        ~s(<r><xsl:element name=""><xsl:attribute name="a"/></xsl:element><xsl:attribute name="b"/></r>)
      )

    assert {:ok, ~s(<r b=""/>)} = XSLT.transform("<r/>", style, compatibility: :xalan)

    style = sheet(~s(<r>ab<xsl:element name="">cd</xsl:element>e</r>))
    assert {:ok, program} = XSLT.compile(style, compatibility: :xalan)
    assert {:ok, "<r>abcde</r>"} = XSLT.transform("<r/>", program, max_nodes: 2)

    assert {:error, [%{code: :limit_exceeded, details: %{limit: :max_string_bytes}}]} =
             XSLT.transform("<r/>", program, max_string_bytes: 4)
  end

  test "bad computed attributes and late copies are ignored only on request" do
    style =
      sheet("""
      <out>
        <xsl:attribute name="1bad">ignored</xsl:attribute>
        <xsl:attribute name="xmlns">ignored</xsl:attribute>
        <xsl:attribute name="p:missing">ignored</xsl:attribute>
        <xsl:attribute name="ok">yes</xsl:attribute>
        <child/>
        <xsl:copy-of select="r/@*"/>
        <xsl:attribute name="ok">late</xsl:attribute>
      </out>
      """)

    input = ~s(<r x="1"/>)
    assert {:error, [%{code: :invalid_name}]} = XSLT.transform(input, style)

    assert {:ok, ~s(<out ok="yes"><child/></out>)} =
             XSLT.transform(input, style, compatibility: :xalan)
  end

  test "a reserved attribute prefix never creates a namespace declaration" do
    style =
      sheet("""
      <out>
        <xsl:attribute name="xmlns:code" namespace="urn:attr">yes</xsl:attribute>
        <xsl:attribute name="p:xmlns" namespace="">ignored</xsl:attribute>
      </out>
      """)

    assert {:error, [%{code: :invalid_name}]} = XSLT.transform("<r/>", style)

    assert {:ok, ~s(<out xmlns:ns1="urn:attr" ns1:code="yes"/>)} =
             XSLT.transform("<r/>", style, compatibility: :xalan)
  end

  test "static QName failures, invalid namespace URIs and late namespace errors remain errors" do
    for {body, code} <- [
          {~s(<r xsl:use-attribute-sets="missing:s"/>), :unbound_prefix},
          {~s(<xsl:element name="ok" namespace="bad uri"/>), :invalid_namespace},
          {~s(<r>child<xsl:copy-of select="r/namespace::*"/></r>), :late_namespace}
        ] do
      assert {:error, [%{code: ^code}]} =
               XSLT.transform("<r/>", sheet(body), compatibility: :xalan)
    end
  end

  test "discard non-text nodes including their descendants in text-only instructions" do
    input = "<r>before<b>lost</b>after</r>"
    copy = ~s|<xsl:copy-of select="r/node()"/>|

    style =
      sheet("""
      <out>
        <xsl:attribute name="a">#{copy}</xsl:attribute>
        <xsl:comment>#{copy}</xsl:comment>
        <xsl:processing-instruction name="p">#{copy}</xsl:processing-instruction>
      </out>
      """)

    assert {:error, [%{code: :invalid_result}]} = XSLT.transform(input, style)

    assert {:ok, ~s(<out a="beforeafter"><!--beforeafter--><?p beforeafter?></out>)} =
             XSLT.transform(input, style, compatibility: :xalan)
  end

  test "repair overlapping comment hyphens, escape PI terminators and skip invalid targets" do
    style =
      sheet("""
      <out>
        <xsl:comment>é---end-</xsl:comment>
        <xsl:processing-instruction name="p">a?>b?></xsl:processing-instruction>
        <xsl:processing-instruction name="Xml">invalid</xsl:processing-instruction>
        <xsl:processing-instruction name=":bad">invalid</xsl:processing-instruction>
      </out>
      """)

    assert {:error, [%{code: :invalid_result}]} = XSLT.transform("<r/>", style)

    assert {:ok, "<out><!--é- - -end- --><?p a? >b? >?></out>"} =
             XSLT.transform("<r/>", style, compatibility: :xalan)
  end

  test "repaired strings still respect the configured size limit" do
    for part <- [
          "<xsl:comment>----</xsl:comment>",
          ~s(<xsl:processing-instruction name="p">?>?></xsl:processing-instruction>)
        ] do
      style = sheet("<r>#{part}</r>")

      assert {:error, [%{code: :limit_exceeded, details: %{limit: :max_string_bytes}}]} =
               XSLT.transform("<r/>", style, compatibility: :xalan, max_string_bytes: 4)
    end
  end

  test "a shallow document copy can apply sets to its enclosing element in Xalan mode" do
    style =
      sheet(
        """
        <out>
          <xsl:copy use-attribute-sets="s">
            <xsl:attribute name="a">override</xsl:attribute>
            <xsl:copy-of select="/"/>
          </xsl:copy>
        </out>
        """,
        """
        <xsl:attribute-set name="s">
          <xsl:attribute name="a">base</xsl:attribute>
          <xsl:attribute name="b">extra</xsl:attribute>
        </xsl:attribute-set>
        """
      )

    assert {:ok, ~s(<out a="override"><r/></out>)} = XSLT.transform("<r/>", style)

    assert {:ok, ~s(<out a="override" b="extra"><r/></out>)} =
             XSLT.transform("<r/>", style, compatibility: :xalan)
  end
end
