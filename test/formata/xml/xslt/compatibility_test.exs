defmodule Formata.XML.XSLT.CompatibilityTest do
  use ExUnit.Case, async: true
  alias Formata.XML.XSLT
  @xsl "http://www.w3.org/1999/XSL/Transform"

  defp sheet(body, attrs \\ "", top \\ "", version \\ "1.0") do
    """
    <xsl:stylesheet xmlns:xsl="#{@xsl}" version="#{version}" #{attrs}>
      <xsl:output omit-xml-declaration="yes"/>
      #{top}
      <xsl:template match="/">#{body}</xsl:template>
    </xsl:stylesheet>
    """
  end

  test "literal result element is an implicit root template" do
    s = """
    <result xmlns:xsl="#{@xsl}" xsl:version="1.0" n="{count(r/v)}">
      <xsl:value-of select="r/v"/>
    </result>
    """

    assert {:ok, xml} = XSLT.transform("<r><v>1</v><v>2</v></r>", s)
    assert String.ends_with?(xml, ~s(<result n="2">1</result>))
    assert {:error, [%{code: :invalid_stylesheet}]} = XSLT.compile("<result version='1.0'/>")
  end

  test "top-level foreign data and attributes cannot trigger a resolver" do
    s =
      sheet(
        ~s(<out><xsl:value-of e:meta="1" select="r"/></out>),
        ~s(xmlns:e="urn:e" exclude-result-prefixes="e" e:title="title"),
        ~s(<e:data><xsl:include href="hidden"/></e:data>)
      )

    assert {:ok, "<out>text</out>"} =
             XSLT.transform("<r>text</r>", s,
               resolver: fn req ->
                 send(self(), req)
                 {:error, :unexpected}
               end
             )

    refute_received %{location: _}
    assert {:error, _} = XSLT.compile(sheet("<out/>", "", "<data/>"))
  end

  test "stylesheet comment and PI removal precedes whitespace stripping" do
    s = sheet("<out>x<!-- c --> <?info data?> <z> <!-- c --> </z></out>")
    assert {:ok, "<out>x  <z/></out>"} = XSLT.transform("<r/>", s)
  end

  test "strict mode checks instruction attributes while forward mode skips unknown options" do
    bad = sheet(~s(<xsl:if test="1" xsl:test="0"><x/></xsl:if>))
    assert {:error, [%{code: :unsupported_feature}]} = XSLT.compile(bad)

    s =
      sheet(
        ~s(<out><xsl:number future="ok" value="2"/></out>),
        "",
        ~s(<xsl:decimal-format future="ok"/>),
        "2.0"
      )

    assert {:ok, "<out>2</out>"} = XSLT.transform("<r/>", s)
  end

  test "extensions select direct fallback sequences in independent scopes" do
    s =
      sheet("""
        <out xsl:extension-element-prefixes="e" xmlns:e="urn:e">
          <e:call>
            <xsl:value-of select="$missing"/>
            <a><xsl:fallback>skip</xsl:fallback></a>
            <xsl:fallback><xsl:variable name="v" select="1"/><xsl:value-of select="$v"/></xsl:fallback>
            <xsl:fallback><xsl:variable name="v" select="2"/><xsl:value-of select="$v"/></xsl:fallback>
          </e:call>
          <xsl:fallback>skip</xsl:fallback>
        </out>
      """)

    assert {:ok, "<out>12</out>"} = XSLT.transform("<r/>", s)
  end

  test "unknown extensions are safe to guard, errors occur only when reached" do
    attrs = ~s(xmlns:e="urn:e" extension-element-prefixes="e")

    s =
      sheet(
        """
          <out>
            <xsl:if test="function-available('e:load')"><xsl:value-of select="e:load()"/></xsl:if>
            <xsl:if test="element-available('e:open')"><e:open/></xsl:if>
          </out>
        """,
        attrs
      )

    assert {:ok, "<out/>"} = XSLT.transform("<r/>", s)

    assert {:error, [%{code: :unsupported_function}]} =
             XSLT.transform("<r/>", sheet(~s|<xsl:value-of select="e:load()"/>|, attrs))

    assert {:ok, program} = XSLT.compile(sheet("<e:open/>", attrs))
    assert {:error, [%{code: :unsupported_feature}]} = XSLT.transform("<r/>", program)
    assert {:error, _} = XSLT.compile(sheet("<out/>", ~s(extension-element-prefixes="e")))
  end

  test "forward-compatible instructions respect local version and still escape output" do
    body = """
    <out>
      <xsl:new><xsl:fallback><xsl:value-of future="ok" select="r"/></xsl:fallback></xsl:new>
    </out>
    """

    assert {:ok, "<out>&amp;</out>"} =
             XSLT.transform("<r>&amp;</r>", sheet(body, "", "<xsl:future/>", "2.0"))

    assert {:error, _} = XSLT.compile(sheet(body))
    assert {:error, _} = XSLT.compile(sheet(body, "", "", "incorrect"))

    assert {:error, _} =
             XSLT.compile(sheet(~s(<out xsl:version="1.0"><xsl:new/></out>), "", "", "2.0"))

    assert {:error, _} =
             XSLT.compile(
               sheet(~s(<xsl:text disable-output-escaping="yes">x</xsl:text>), "", "", "2.0")
             )
  end

  test "message text stays out of the result and delivery is per transform" do
    s = sheet(~s(<out><xsl:message>a<em><xsl:value-of select="r"/></em></xsl:message></out>))
    assert {:ok, p} = XSLT.compile(s)
    assert {:ok, "<out/>"} = XSLT.transform("<r>&amp;</r>", p, on_message: &send(self(), &1))
    assert_received %{message: "a&", terminate: false}
    assert {:ok, "<out/>"} = XSLT.transform("<r/>", p)
    refute_received %{message: _}

    assert {:error, [%{code: :message_handler_failed}]} =
             XSLT.transform("<r/>", p, on_message: fn _ -> raise "bad" end)

    assert {:error, [%{code: :invalid_option}]} = XSLT.transform("<r/>", p, on_message: true)

    assert {:error, [%{code: :limit_exceeded}]} =
             XSLT.transform("<r>x</r>", p, max_string_bytes: 1)

    assert {:error, _} = XSLT.compile(sheet(~s(<xsl:message terminate="true"/>)))
  end

  test "termination delivers the message and aborts the entire result" do
    s = sheet(~s(<out><xsl:message terminate="yes">stop</xsl:message></out>))

    assert {:error, [%{code: :terminated, details: %{message: "stop"}}]} =
             XSLT.transform("<r/>", s, on_message: &send(self(), &1))

    assert_received %{message: "stop", terminate: true}
    assert {:error, [%{code: :terminated}]} = XSLT.transform("<r/>", s)
  end

  test "sort attributes evaluate once in the caller context, select runs per row" do
    s =
      sheet("""
      <out><xsl:for-each select="r"><xsl:for-each select="v">
        <xsl:sort lang="{@lang}" data-type="{@type}" order="{@dir}" case-order="{@first}"/>
        <xsl:value-of select="."/>
      </xsl:for-each></xsl:for-each></out>
      """)

    data =
      ~s(<r lang="en" type="text" dir="ascending" first="lower-first"><v>B</v><v>A</v><v>a</v></r>)

    assert {:ok, "<out>aAB</out>"} = XSLT.transform(data, s)
    accented = String.replace(data, "A", "Ÿ") |> String.replace("a</v>", "ÿ</v>")
    assert {:ok, "<out>BÿŸ</out>"} = XSLT.transform(accented, s)
    assert {:ok, "<out>AaB</out>"} = XSLT.transform(String.replace(data, "lower", "upper"), s)

    assert {:error, [%{code: :unsupported_feature}]} =
             XSLT.transform(String.replace(data, "lower", "invalid"), s)

    assert {:ok, "<out>102</out>"} =
             XSLT.transform(
               ~s(<r lang="en" type="number" dir="descending" first="lower-first"><v>2</v><v>10</v></r>),
               s
             )
  end
end
