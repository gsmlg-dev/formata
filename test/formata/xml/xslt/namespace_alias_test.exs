defmodule Formata.XML.XSLT.NamespaceAliasTest do
  use ExUnit.Case, async: true
  alias Formata.XML
  alias Formata.XML.XSLT

  @xsl "http://www.w3.org/1999/XSL/Transform"
  @source "urn:source"
  @target "urn:target"
  @alias_decl ~s(<xsl:namespace-alias stylesheet-prefix="s" result-prefix="t"/>)

  defp sheet(body) do
    """
    <xsl:stylesheet version="1.0" xmlns:xsl="#{@xsl}" xmlns:s="#{@source}" xmlns:t="#{@target}">
      #{body}
    </xsl:stylesheet>
    """
  end

  defp result(body, xml \\ "<r/>", opts \\ []) do
    assert {:ok, doc} = XSLT.transform_to_document(xml, sheet(body), opts)
    assert {:ok, encoded} = XML.encode(doc)
    assert {:ok, ^doc} = XML.decode(encoded)
    doc.root
  end

  test "literal names and namespace bindings change by URI while XPath and computed names retain scope" do
    root =
      result(
        """
        #{@alias_decl}
        <xsl:template match="/">
          <s:out xmlns:p="#{@source}" p:x="{s:in/@v}" y="s:in">
            <p:a/>
            <xsl:element name="s:b"><xsl:attribute name="s:x">b</xsl:attribute></xsl:element>
            <xsl:copy-of select="s:in"/>
          </s:out>
        </xsl:template>
        """,
        ~s(<s:in xmlns:s="#{@source}" v="source"/>)
      )

    assert root.name.uri == @target
    assert root.namespaces["s"] == @target
    assert root.namespaces["p"] == @target
    assert XML.attribute(root, {@target, "x"}) == "source"
    assert XML.attribute(root, "y") == "s:in"
    assert [a, b, c] = root.children
    assert a.name.uri == @target
    assert b.name.uri == @source
    assert XML.attribute(b, {@source, "x"}) == "b"
    assert c.name.uri == @source
  end

  test "an alias can generate an executable stylesheet" do
    root =
      result("""
      <xsl:namespace-alias stylesheet-prefix="s" result-prefix="xsl"/>
      <xsl:template match="/">
        <s:stylesheet version="1.0">
          <s:output method="text"/>
          <s:template match="/"><s:value-of select="r"/></s:template>
        </s:stylesheet>
      </xsl:template>
      """)

    assert root.name.uri == @xsl
    assert {:ok, "yes"} = XML.transform("<r>yes</r>", root)
  end

  test "default namespaces resolve on declarations and unqualified attributes remain unqualified" do
    root =
      result("""
      <xsl:namespace-alias xmlns="#{@source}" stylesheet-prefix="#default" result-prefix="t"/>
      <xsl:namespace-alias xmlns="urn:final" stylesheet-prefix="t" result-prefix="#default"/>
      <xsl:template match="/">
        <out xmlns="#{@source}" x="one" s:y="two" t:z="three">
          <child xmlns=""/>
        </out>
      </xsl:template>
      """)

    assert root.name.uri == @target
    assert XML.attribute(root, "x") == "one"
    assert XML.attribute(root, {@target, "y"}) == "two"
    assert XML.attribute(root, {"urn:final", "z"}) == "three"
    assert [child] = root.children
    assert is_nil(child.name.uri)
  end

  test "a higher rank resolves conflicting imports, while an included declaration can conflict locally" do
    other = ~s(<xsl:namespace-alias xmlns:u="urn:other" stylesheet-prefix="s" result-prefix="u"/>)
    template = ~s(<xsl:template match="/"><s:item/></xsl:template>)
    resolver = fn %{uri: "base"} -> {:ok, sheet(other <> @alias_decl <> template)} end
    body = ~s(<xsl:import href="base"/>) <> @alias_decl
    root = result(body, "<r/>", resolver: resolver)
    assert root.name.uri == @target

    assert {:error, [%{code: :invalid_stylesheet}]} =
             XSLT.compile(sheet(~s(<xsl:include href="base"/>)), resolver: resolver)
  end

  test "attribute collisions use the last value and the xml prefix stays reserved" do
    root =
      result("""
      #{@alias_decl}
      <xsl:namespace-alias stylesheet-prefix="s" result-prefix="t"/>
      <xsl:namespace-alias xmlns:a="urn:another" stylesheet-prefix="a" result-prefix="xml"/>
      <xsl:template match="/">
        <out xmlns:p="urn:another" s:x="one" t:x="two" p:lang="en"/>
      </xsl:template>
      """)

    assert length(root.attributes) == 2
    assert XML.attribute(root, {@target, "x"}) == "two"
    assert XML.attribute(root, {"http://www.w3.org/XML/1998/namespace", "lang"}) == "en"
  end

  test "invalid declarations fail at compile time" do
    assert {:error, [%{code: :unbound_prefix}]} =
             XSLT.compile(
               sheet(~s(<xsl:namespace-alias stylesheet-prefix="bad" result-prefix="t"/>))
             )

    for decl <- [
          "<xsl:namespace-alias/>",
          ~s(<xsl:namespace-alias stylesheet-prefix="s" other="t"/>),
          ~s(<xsl:namespace-alias stylesheet-prefix="s" result-prefix="t"><s:x/></xsl:namespace-alias>)
        ] do
      assert {:error, [%{code: :invalid_stylesheet}]} = XSLT.compile(sheet(decl))
    end
  end
end
