defmodule Formata.XML.XSLT.HTMLTest do
  use ExUnit.Case, async: true
  alias Formata.XML.XSLT

  defp sheet(body, out \\ "") do
    """
    <xsl:stylesheet version="1.0" xmlns:xsl="http://www.w3.org/1999/XSL/Transform">
      <xsl:output method="html" #{out}/>
      <xsl:template match="/">#{body}</xsl:template>
    </xsl:stylesheet>
    """
  end

  defp xalan(style, opts \\ []),
    do: XSLT.transform("<r/>", style, [compatibility: :xalan] ++ opts)

  test "Xalan layout leaves adjacent inline elements and preformatted text intact" do
    style =
      sheet("""
      <html><head><title>News</title></head><body>
        <a href="#"><img src="icon.png"/></a><span>x</span>
        <table><tr><td>A</td><td>B</td></tr></table>
        <pre> a <b>b</b> c </pre>
        <div xml:space="preserve"><p>A</p><p>B</p></div>
      </body></html>
      """)

    expected = """
    <html>
    <head>
    <META http-equiv="Content-Type" content="text/html; charset=UTF-8">
    <title>News</title>
    </head>
    <body>
    <a href="#"><img src="icon.png"></a><span>x</span>
    <table>
    <tr>
    <td>A</td><td>B</td>
    </tr>
    </table>
    <pre> a <b>b</b> c </pre>
    <div xml:space="preserve"><p>A</p><p>B</p></div>
    </body>
    </html>
    """

    assert {:ok, ^expected} = xalan(style)
    assert {:ok, strict} = XSLT.transform("<r/>", style)
    assert strict =~ "<html><head><meta "
  end

  test "Xalan doctype and top-level processing instructions precede the compact body" do
    style =
      sheet(
        """
        <xsl:processing-instruction name="info">v</xsl:processing-instruction>
        <html><OPTION selected="SELECTED"/><input disabled="false"/></html>
        """,
        ~s(doctype-public="id" doctype-system="file" indent="no")
      )

    assert {:ok,
            ~s(<!DOCTYPE HTML PUBLIC "id" "file">\n<?info v>\n<html><OPTION selected></OPTION><input disabled="false"></html>)} =
             xalan(style)
  end

  test "HTML named references have separate contexts from raw text, URI bytes and XML" do
    style =
      sheet(
        """
        <div title="à">é €™Ω<script>©</script>
          <a href="雪 &quot; &amp;{{x}}">x</a>
          <x:p xmlns:x="urn:x" x:lang="é">© &amp; &lt;</x:p>
        </div>
        """,
        ~s(indent="no")
      )

    expected =
      ~s(<div title="&agrave;">&eacute;&nbsp;&euro;&trade;Ω<script>©</script><a href="%E9%9B%AA %22 &amp;{x}">x</a><x:p xmlns:x="urn:x" x:lang="é">© &amp; &lt;</x:p></div>)

    assert {:ok, ^expected} = xalan(style)
  end

  test "each profile handles unrepresentable HTML characters without losing script data" do
    style = sheet("<head/><p title='Ω'>©文</p>", ~s(encoding="us-ascii" indent="no"))

    assert {:ok,
            ~s(<head><meta http-equiv="Content-Type" content="text/html; charset=US-ASCII"></head><p title="&#937;">&#169;&#25991;</p>)} =
             XSLT.transform("<r/>", style)

    assert {:ok,
            ~s(<head><META http-equiv="Content-Type" content="text/html; charset=US-ASCII"></head><p title="&#937;">&copy;&#25991;</p>)} =
             xalan(style)

    script = sheet("<script>文</script>", ~s(encoding="ISO-8859-1"))
    assert {:error, [%{code: :unrepresentable}]} = xalan(script)
  end

  test "the output cap includes expanded references, generated markup and the final newline" do
    text = String.duplicate("a", 4095)
    style = sheet(~s(<html><head/><p title="#{text}©">#{text}雪</p></html>))
    assert {:ok, out} = xalan(style)
    assert out =~ ~s(<p title="#{text}&copy;">#{text}雪</p>)
    assert {:ok, ^out} = xalan(style, max_output_bytes: byte_size(out))

    assert {:error, [%{code: :limit_exceeded, details: %{limit: :max_output_bytes}}]} =
             xalan(style, max_output_bytes: byte_size(out) - 1)
  end

  test "raw segments require explicit authorization, even with the Xalan profile" do
    style =
      sheet(~s(<p>&lt;<xsl:text disable-output-escaping="yes">&lt;br&gt;</xsl:text>&gt;</p>))

    assert {:error, [%{code: :unsupported_feature}]} = xalan(style)
    assert {:ok, "<p>&lt;<br>&gt;</p>\n"} = xalan(style, allow_disable_output_escaping: true)
  end
end
