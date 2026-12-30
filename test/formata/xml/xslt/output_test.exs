defmodule Formata.XML.XSLT.OutputTest do
  use ExUnit.Case, async: true
  alias Formata.XML
  alias Formata.XML.XSLT

  defp sheet(body, opts) do
    """
    <xsl:stylesheet version="1.0" xmlns:xsl="http://www.w3.org/1999/XSL/Transform">
      <xsl:output #{opts}/>
      <xsl:template match="/">#{body}</xsl:template>
    </xsl:stylesheet>
    """
  end

  defp html(body, opts \\ ""), do: sheet(body, ~s(method="html" indent="no" #{opts}))
  defp text(body), do: sheet(body, ~s(method="text" encoding="utf-8"))

  test "generate-id identifies occurrences and uses the first node in document order" do
    style =
      text("""
      <xsl:value-of select="generate-id(r/a) = generate-id(r/a[1])"/>
      <xsl:value-of select="generate-id(r/a[1]) = generate-id(r/a[2])"/>
      <xsl:value-of select="generate-id(r/b)"/>
      """)

    assert {:ok, "truefalse"} = XML.transform("<r><a/><a/></r>", style)
    assert {:error, [_]} = XML.xpath("<r/>", "generate-id(/)")
  end

  test "text output preserves raw text in tree order without markup, comments or PI" do
    style =
      text("""
      <xsl:text>雪</xsl:text><xsl:comment>ignore</xsl:comment>
      <a x="1">A &amp; B<xsl:processing-instruction name="ignore"/></a>
      <b><xsl:value-of select="r"/><c>!</c></b>
      """)

    assert {:ok, "雪A & B<b>!"} = XML.transform("<r>&lt;b&gt;</r>", style)
    assert {:ok, ""} = XML.transform("<r/>", text(""))
    assert {:error, [%{code: :invalid_result}]} = XSLT.transform_to_document("<r/>", style)
  end

  test "single-element trees retain structure independently of text or HTML serialization" do
    for style <- [html("<html><br/></html>"), text("<html><br/></html>")] do
      assert {:ok, tree} = XSLT.transform_to_document("<r/>", style)
      assert tree.root.name.local == "html"
      assert [child] = tree.root.children
      assert child.name.local == "br"
    end
  end

  test "the first result element selects HTML if no method is specified" do
    style =
      sheet(
        """
        <xsl:comment>a</xsl:comment><xsl:text> </xsl:text>
        <HtMl><body><Br/><i/></body></HtMl>
        """,
        ""
      )

    assert {:ok, "<!--a--> <HtMl><body><Br><i></i></body></HtMl>"} = XML.transform("<r/>", style)
    xml = sheet("<html><br/></html>", ~s(method="xml" omit-xml-declaration="yes"))
    assert {:ok, "<html><br/></html>"} = XML.transform("<r/>", xml)
    ns = sheet(~s(<html xmlns="urn:x"><br/></html>), ~s(omit-xml-declaration="yes"))
    assert {:ok, ~s(<html xmlns="urn:x"><br/></html>)} = XML.transform("<r/>", ns)
  end

  test "HTML void elements, boolean attributes, mixed case and empty containers" do
    style =
      html("""
      <div><HR/><input disabled="disabled" checked="CHECKED" value="b"/>
        <select multiple="multiple"><option selected="selected"/></select>
        <img src="image.png"/><p/><x-item/></div>
      """)

    assert {:ok,
            ~s(<div><HR><input disabled checked value="b"><select multiple><option selected></option></select><img src="image.png"><p></p><x-item></x-item></div>)} =
             XML.transform("<r/>", style)

    assert {:error, [%{code: :invalid_result}]} = XML.transform("<r/>", html("<br>bad</br>"))
  end

  test "ordinary text escapes, script and style retain raw text" do
    style =
      html("""
      <script>if (a &lt; b &amp;&amp; b &gt; c) f()</script>
      <STYLE><![CDATA[p > a { color:red }]]></STYLE>
      <p>x &amp; y &lt; z</p>
      """)

    assert {:ok,
            "<script>if (a < b && b > c) f()</script><STYLE>p > a { color:red }</STYLE><p>x &amp; y &lt; z</p>"} =
             XML.transform("<r/>", style)
  end

  test "HTML attribute escaping and UTF-8 URL bytes respect AVT literals" do
    style = html(~s(<a href="/雪 x?a=1&amp;b=2" title="&lt; &amp; &quot; &amp;{{example}};"/>))

    assert {:ok, ~s(<a href="/%E9%9B%AA%20x?a=1&amp;b=2" title="< &amp; &quot; &{example};"></a>)} =
             XML.transform("<r/>", style)
  end

  test "namespace-qualified elements and attributes keep XML rules" do
    style =
      html("""
      <div xmlns:h="urn:h"><h:br/><h:input checked="checked"/>
        <h:script>a &lt; b &amp; c</h:script>
        <input h:checked="checked" h:href="雪"/>
      </div>
      """)

    assert {:ok,
            ~s(<div xmlns:h="urn:h"><h:br/><h:input checked="checked"/><h:script>a &lt; b &amp; c</h:script><input h:checked="checked" h:href="雪"></div>)} =
             XML.transform("<r/>", style)
  end

  test "head starts with one actual encoding declaration and preserves unrelated metadata" do
    style =
      html(
        """
        <HEAD><title>Title</title><meta http-equiv="content-type" content="old"/>
          <meta charset="latin1"/><meta name="x"/></HEAD>
        """,
        ~s(media-type="text/html")
      )

    assert {:ok,
            ~s(<HEAD><meta http-equiv="Content-Type" content="text/html; charset=UTF-8"><title>Title</title><meta name="x"></HEAD>)} =
             XML.transform("<r/>", style)
  end

  test "doctype precedes only the first element, after comments and processing instructions" do
    style =
      html(
        """
        <xsl:processing-instruction name="p">test</xsl:processing-instruction>
        <xsl:comment>start</xsl:comment><div/><div/>
        """,
        ~s(doctype-public="example" doctype-system="urn:html")
      )

    assert {:ok,
            ~s(<?p test><!--start--><!DOCTYPE html PUBLIC "example" "urn:html"><div></div><div></div>)} =
             XML.transform("<r/>", style)

    assert {:error, [%{code: :invalid_result}]} =
             XML.transform("<r/>", html("<html/>", ~s(doctype-system="&gt;&lt;bad&gt;")))

    assert {:error, [%{code: :invalid_result}]} =
             XML.transform(
               "<r/>",
               html(~s(<xsl:processing-instruction name="p">a&gt;b</xsl:processing-instruction>))
             )
  end

  test "serialized bytes include generated metadata, escaping, and multibyte characters" do
    for style <- [
          text("<container><xsl:text>雪!</xsl:text></container>"),
          html("<head/>"),
          html("<p>&amp;&amp;</p>"),
          html(~s(<a href="/雪"/>))
        ] do
      assert {:ok, expected} = XML.transform("<r/>", style)

      assert {:ok, ^expected} =
               XML.transform("<r/>", style, max_output_bytes: byte_size(expected))

      assert {:error, [%{code: :limit_exceeded, details: %{limit: :max_output_bytes}}]} =
               XML.transform("<r/>", style, max_output_bytes: byte_size(expected) - 1)
    end
  end

  test "an HTML ampersand exception can span escape chunks" do
    pad = String.duplicate("a", 4095)
    style = html(~s(<div title="#{pad}&amp;{{x}}; &amp;"/>))
    assert {:ok, out} = XML.transform("<r/>", style)
    assert out == ~s(<div title="#{pad}&{x}; &amp;"></div>)
  end
end
