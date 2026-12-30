defmodule Formata.XML.XSLT.SerializationTest do
  use ExUnit.Case, async: true
  alias Formata.XML
  alias Formata.XML.XSLT

  defp style(outputs, body) do
    """
    <xsl:stylesheet xmlns:xsl="http://www.w3.org/1999/XSL/Transform" version="1.0">
      #{outputs}
      <xsl:template match="/">#{body}</xsl:template>
    </xsl:stylesheet>
    """
  end

  defp xml(opts, body), do: style(~s(<xsl:output omit-xml-declaration="yes" #{opts}/>), body)

  test "CDATA declarations use their own default and qualified namespaces before merging" do
    sheet =
      style(
        """
        <xsl:output cdata-section-elements="x" xmlns="urn:a" omit-xml-declaration="yes"/>
        <xsl:output cdata-section-elements="q:x y" xmlns:q="urn:b"/>
        """,
        """
        <r xmlns:a="urn:a" xmlns:b="urn:b">
          <x>&amp;</x><a:x>abc</a:x><b:x>&amp;<sub>&lt;</sub>more</b:x><y>z</y>
        </r>
        """
      )

    assert {:ok, output} = XML.transform("<r/>", sheet)

    assert output ==
             ~s|<r xmlns:a="urn:a" xmlns:b="urn:b"><x>&amp;</x><a:x><![CDATA[abc]]></a:x><b:x><![CDATA[&]]><sub>&lt;</sub><![CDATA[more]]></b:x><y><![CDATA[z]]></y></r>|

    assert {:ok, doc} = XSLT.transform_to_document("<r/>", sheet)
    assert {:ok, compact} = XML.encode(doc)
    refute compact =~ "<![CDATA["
  end

  test "CDATA declarations survive import precedence while overridden output properties do not" do
    base = style(~s(<xsl:output cdata-section-elements="x" encoding="US-ASCII"/>), "<unused/>")

    sheet =
      style(
        """
        <xsl:import href="base"/>
        <xsl:output cdata-section-elements="y" encoding="UTF-8" omit-xml-declaration="yes"/>
        """,
        "<r><x>雪</x><y>b</y></r>"
      )

    assert {:ok, "<r><x><![CDATA[雪]]></x><y><![CDATA[b]]></y></r>"} =
             XML.transform("<r/>", sheet, resolver: fn %{uri: "base"} -> {:ok, base} end)
  end

  test "invalid or unbound CDATA names fail during compilation" do
    for name <- ["p:x", "x:y:z", "1", "*", "xmlns:x"] do
      assert {:error, [_]} = XSLT.compile(xml(~s(cdata-section-elements="#{name}"), "<x/>"))
    end
  end

  test "CDATA splits terminators across byte boundaries and round-trips carriage returns" do
    sheet = xml(~s(cdata-section-elements="x"), ~s(<x><xsl:value-of select="r"/></x>))

    for pad <- [0, 8189, 8190, 8191, 8192, 16_383] do
      prefix = String.duplicate("a", pad)
      input = "<r>#{prefix}]]&gt;雪&#13;&amp;</r>"
      assert {:ok, bytes} = XML.transform(input, sheet)
      assert bytes == "<x><![CDATA[#{prefix}]]]]><![CDATA[>雪]]>&#xD;<![CDATA[&]]></x>"
      assert {:ok, doc} = XML.decode(bytes)
      assert XML.text(doc) == prefix <> "]]>雪\r&"
    end
  end

  test "XML doctype uses the qualified first element name and is never resolved" do
    sheet =
      style(
        ~s(<xsl:output doctype-public="-//EXAMPLE//EN" doctype-system="urn:catalog"/>),
        ~s(<xsl:comment>prolog</xsl:comment><p:x xmlns:p="urn:a"/>)
      )

    assert {:ok, output} =
             XML.transform("<r/>", sheet, resolver: fn _ -> flunk("doctype resolution") end)

    assert output ==
             ~s|<?xml version="1.0" encoding="UTF-8"?>\n<!--prolog--><!DOCTYPE p:x PUBLIC "-//EXAMPLE//EN" "urn:catalog">\n<p:x xmlns:p="urn:a"/>|

    assert {:error, [%{code: :doctype}]} = XML.decode(output)
    assert {:ok, "<r/>"} = XML.transform("<r/>", xml(~s(doctype-public="ignored"), "<r/>"))

    assert {:ok, ~s|<!DOCTYPE x SYSTEM 'a"b'>\n<x/>|} =
             XML.transform("<r/>", xml(~s(doctype-system="a&quot;b"), "<x/>"))
  end

  test "unsafe external identifier syntax fails without exposing markup" do
    for attrs <- [
          ~s(doctype-system="a&quot;b'c"),
          ~s(doctype-system="a&gt;&lt;evil"),
          ~s(doctype-system="urn:fragment#id"),
          ~s(doctype-public="bad&amp;" doctype-system="safe")
        ] do
      assert {:error, [%{code: :invalid_result}]} = XML.transform("<r/>", xml(attrs, "<x/>"))
    end
  end

  test "indentation is conservative in mixed content and follows inherited xml:space" do
    sheet =
      xml(
        ~s(indent="yes"),
        """
        <xsl:comment>before</xsl:comment>
        <r><p>L<b/>R</p><x xml:space="preserve"><y><z/></y><v xml:space="default"><w/></v></x></r>
        <xsl:comment>after</xsl:comment>
        """
      )

    assert {:ok, out} = XML.transform("<r/>", sheet)

    assert out == """
           <!--before-->
           <r>
           <p>L<b/>R</p>
           <x xml:space="preserve"><y><z/></y><v xml:space="default">
           <w/>
           </v></x>
           </r>
           <!--after-->
           """

    assert {:ok, tree} = XSLT.transform_to_document("<r/>", sheet)
    assert length(tree.root.children) == 2
  end

  test "explicit HTML indentation keeps inline, mixed and preformatted content intact" do
    sheet =
      style(~s(<xsl:output method="html" indent="yes"/>), """
        <html>
          <head><title>Title</title></head>
          <body>
            <p>one<b/>two</p>
            <div><i/><b/></div>
            <pre><div><p>t</p></div></pre>
            <div><div/><hr/></div>
          </body>
        </html>
      """)

    assert {:ok, result} = XML.transform("<r/>", sheet)

    assert result ==
             String.trim_trailing("""
             <html>
             <head>
             <meta http-equiv="Content-Type" content="text/html; charset=UTF-8">
             <title>Title</title>
             </head>
             <body>
             <p>one<b></b>two</p>
             <div><i></i><b></b></div>
             <pre><div><p>t</p></div></pre>
             <div>
             <div></div>
             <hr>
             </div>
             </body>
             </html>
             """)

    assert {:error, [%{code: :limit_exceeded}]} =
             XML.transform("<r/>", sheet, max_output_bytes: byte_size(result) - 1)
  end

  test "limits include serialization-only markup and count actual CDATA bytes" do
    for sheet <- [
          xml(~s(cdata-section-elements="r"), "<r>]]&gt;雪</r>"),
          xml(~s(cdata-section-elements="r"), "<r>#{String.duplicate("&amp;", 100)}</r>"),
          xml(~s(indent="yes"), "<r><x/><y/></r>"),
          xml(~s(doctype-system="urn:x"), "<r/>")
        ] do
      assert {:ok, bytes} = XML.transform("<r/>", sheet)
      assert {:ok, ^bytes} = XML.transform("<r/>", sheet, max_output_bytes: byte_size(bytes))

      for run <- [&XSLT.transform/3, &XSLT.transform_to_document/3] do
        assert {:error, [%{code: :limit_exceeded}]} =
                 run.("<r/>", sheet, max_output_bytes: byte_size(bytes) - 1)
      end
    end
  end
end
