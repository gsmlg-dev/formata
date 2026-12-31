defmodule Formata.XML.XSLT.EscapingTest do
  use ExUnit.Case, async: true

  alias Formata.XML
  alias Formata.XML.XSLT

  @allow [allow_disable_output_escaping: true]
  @xalan [compatibility: :xalan]
  @text ~s(<xsl:text disable-output-escaping="yes">&lt;b/&gt;</xsl:text>)
  @source "<r>&lt;i/&gt;</r>"

  defp style(body, out \\ ~s(omit-xml-declaration="yes")) do
    """
    <xsl:stylesheet xmlns:xsl="http://www.w3.org/1999/XSL/Transform" version="1.0">
      <xsl:output #{out}/>
      <xsl:template match="/">#{body}</xsl:template>
    </xsl:stylesheet>
    """
  end

  test "compatibility never authorizes raw output, even for an imported module" do
    sheet = style("<r>#{@text}</r>")

    for options <- [[], @xalan, [allow_disable_output_escaping: false]] do
      assert {:error, [%{code: :unsupported_feature}]} = XSLT.compile(sheet, options)
    end

    parent = """
    <xsl:stylesheet xmlns:xsl="http://www.w3.org/1999/XSL/Transform" version="1.0">
      <xsl:import href="other"/>
    </xsl:stylesheet>
    """

    opts = [resolver: fn _ -> {:ok, sheet} end]
    assert {:error, [%{code: :unsupported_feature}]} = XSLT.compile(parent, opts)
    assert {:ok, program} = XSLT.compile(parent, opts ++ @allow)
    assert {:ok, "<r><b/></r>"} = XSLT.transform(@source, program)
    assert {:error, [%{code: :invalid_option}]} = XSLT.transform(@source, program, @allow)
    assert {:error, [%{code: :invalid_option}]} = XSLT.transform(@source, program, @xalan)

    for invalid <- [[compatibility: true], [allow_disable_output_escaping: :yes]] do
      assert {:error, [%{code: :invalid_option}]} = XSLT.compile(sheet, invalid)
    end

    assert {:error, [%{code: :invalid_stylesheet}]} =
             XSLT.compile(style(String.replace(@text, "yes", "maybe")), @allow)
  end

  test "the hint stays local to the selected text and never reaches the public tree" do
    body = ~s(<p>&amp;#{@text}<xsl:value-of disable-output-escaping="yes" select="r"/>&lt;</p>)
    assert {:ok, p} = XSLT.compile(style(body), @allow)
    assert {:ok, "<p>&amp;<b/><i/>&lt;</p>"} = XSLT.transform(@source, p)
    assert {:ok, doc} = XSLT.transform_to_document(@source, p)
    assert doc.root.children == ["&<b/><i/><"]
    assert {:ok, "<p>&amp;&lt;b/&gt;&lt;i/&gt;&lt;</p>"} = XML.encode(doc)

    assert {:error, [%{code: :unrepresentable}]} =
             XML.encode(%{doc.root | children: [{:raw, "<b/>"}]})

    assert {:ok, "<p>&amp;<b/><i/>&lt;</p>"} =
             XSLT.transform(@source, style(body, ~s(method="html")), @allow)

    assert {:ok, "&<b/><i/><"} =
             XSLT.transform(@source, style(body, ~s(method="text")), @allow)
  end

  test "copy-of preserves fragment hints and string conversions discard them" do
    body = """
    <xsl:variable name="frag">#{@text}</xsl:variable>
    <p>
      <xsl:attribute name="a"><xsl:copy-of select="$frag"/></xsl:attribute>
      <xsl:comment>#{@text}</xsl:comment>
      <xsl:copy-of select="$frag"/><xsl:value-of select="$frag"/>
    </p>
    """

    assert {:ok, ~s(<p a="&lt;b/&gt;"><!--<b/>--><b/>&lt;b/&gt;</p>)} =
             XSLT.transform(@source, style(body), @allow)

    assert {:ok, tree} = XSLT.transform_to_document(@source, style(body), @allow)
    assert XML.text(tree) == "<b/><b/>"
  end

  test "ordinary and raw runs share text and node budgets, raw bytes are charged" do
    sheet = style("<p>A#{@text}Z</p>")
    assert {:ok, program} = XSLT.compile(sheet, @allow)

    assert {:ok, "<p>A<b/>Z</p>"} =
             XSLT.transform("<r/>", program,
               max_nodes: 2,
               max_string_bytes: 6,
               max_output_bytes: 13
             )

    for opts <- [[max_nodes: 1], [max_string_bytes: 5], [max_output_bytes: 12]] do
      assert {:error, [%{code: :limit_exceeded}]} = XSLT.transform("<r/>", program, opts)
    end

    cdata = ~s(cdata-section-elements="p" omit-xml-declaration="yes")

    assert {:ok, "<p><![CDATA[A]]><b/><![CDATA[Z]]></p>"} =
             XSLT.transform(@source, style("<p>A#{@text}Z</p>", cdata), @allow)
  end

  test "only the compatibility serializer accepts XML fragments" do
    for {source, expected} <- [
          {"<xsl:comment>ok</xsl:comment>", "<!--ok-->"},
          {"<a/>x<b/>", "<a/>x<b/>"}
        ] do
      sheet = style(source)
      assert {:error, [%{code: :invalid_result}]} = XSLT.transform(@source, sheet)
      assert {:ok, ^expected} = XSLT.transform(@source, sheet, @xalan)

      assert {:error, [%{code: :invalid_result}]} =
               XSLT.transform_to_document(@source, sheet, @xalan)
    end
  end

  test "Xalan strips whitespace across comments and treats PIs as boundaries" do
    body = style("<p>  <!-- c -->x<b/>  <?t y?>z</p>")
    assert {:ok, "<p>  x<b/>  z</p>"} = XSLT.transform(@source, body)
    assert {:ok, "<p>  x<b/>z</p>"} = XSLT.transform(@source, body, @xalan)
    literal = style(~s(<p xsl:extra="unknown" a="ok"/>))
    assert {:error, [%{code: :unsupported_feature}]} = XSLT.compile(literal)
    assert {:ok, ~s(<p a="ok"/>)} = XSLT.transform(@source, literal, @xalan)
  end
end
