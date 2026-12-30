defmodule Formata.XML.XSLTTest do
  use ExUnit.Case, async: true
  alias Formata.XML
  alias Formata.XML.XSLT
  doctest Formata.XML.XSLT

  @xsl "http://www.w3.org/1999/XSL/Transform"
  defp sheet(body, attrs \\ "") do
    """
    <xsl:stylesheet xmlns:xsl="#{@xsl}" version="1.0" #{attrs}>
      <xsl:output omit-xml-declaration="yes"/>
      #{body}
    </xsl:stylesheet>
    """
  end

  defp entry(body), do: sheet(~s(<xsl:template match="/">#{body}</xsl:template>))

  defp render(style, input \\ "<r/>", opts \\ []) do
    assert {:ok, out} = XSLT.transform(input, style, opts)
    out
  end

  test "compile once and run XML document, standalone tree and text" do
    style = entry(~s(<out><xsl:value-of select="r/@i"/></out>))
    {:ok, ast} = XML.decode(style)
    {:ok, input} = XML.decode(~s(<r i="A"/>))

    for source <- [style, ast, ast.root] do
      assert {:ok, compiled} = XSLT.compile(source)

      for doc <- [input, input.root] do
        assert render(compiled, doc) == "<out>A</out>"
        assert {:ok, result} = XSLT.transform_to_document(doc, compiled)
        assert {:ok, "<out>A</out>"} = XML.encode(result)
      end

      assert render(compiled, ~s(<r i="B"/>)) == "<out>B</out>"
    end
  end

  test "honor XML declaration defaults, namespace aliases and standalone" do
    style = """
    <s:transform xmlns:s="#{@xsl}" version="1.0">
      <s:output method="xml" encoding="utf-8" standalone="no"/>
      <s:template match="r"><out/></s:template>
    </s:transform>
    """

    assert render(style) == ~s(<?xml version="1.0" encoding="UTF-8" standalone="no"?><out/>)
  end

  test "priority, declaration order, pattern predicates, union branches and built-in rules" do
    style =
      sheet("""
      <xsl:template match="/"><out><xsl:apply-templates/></out></xsl:template>
      <xsl:template match="a"><first/></xsl:template>
      <xsl:template match="a"><second/></xsl:template>
      <xsl:template match="a[1] | b"><u/></xsl:template>
      <xsl:template match="r/a[2]" priority="2"><high/></xsl:template>
      <xsl:template match="a[2]"><medium/></xsl:template>
      <xsl:template match="b"><later/></xsl:template>
      """)

    input = "<r>before<a/><a/><a/><b/><c>after</c><!--skip--><?p i?></r>"
    assert render(style, input) == "<out>before<u/><high/><second/><later/>after</out>"
  end

  test "matches by expanded name, including namespaced wildcard and modes" do
    style =
      sheet(
        """
        <xsl:template match="/"><out><xsl:apply-templates select="r/*" mode="p:m"/></out></xsl:template>
        <xsl:template match="p:x"><wrong/></xsl:template>
        <xsl:template match="p:x" mode="p:m"><x/></xsl:template>
        <xsl:template match="p:*" mode="p:m"><other/></xsl:template>
        <xsl:template match="*" mode="p:m"><none/></xsl:template>
        """,
        ~s(xmlns:p="urn:test" exclude-result-prefixes="p")
      )

    assert render(style, ~s(<r xmlns:q="urn:test"><q:x/><q:y/><x/></r>)) ==
             "<out><x/><other/><none/></out>"
  end

  test "named calls see global variables, explicit parameters, and their own lexical variables" do
    style =
      sheet("""
      <xsl:variable name="g" select="concat($p,'!')"/>
      <xsl:param name="p" select="'default'"/>
      <xsl:template match="/">
        <xsl:variable name="g" select="'local'"/>
        <out>
          <xsl:call-template name="emit">
            <xsl:with-param name="name" select="$g"/>
          </xsl:call-template>
          <xsl:call-template name="emit"/>
        </out>
      </xsl:template>
      <xsl:template name="emit">
        <xsl:param name="name" select="$g"/>
        <xsl:param name="second" select="concat($name, '/')"/>
        <v g="{$g}" n="{$second}"/>
      </xsl:template>
      """)

    assert render(style, "<r/>", params: %{"p" => "你好"}) ==
             ~s(<out><v g="你好!" n="local/"/><v g="你好!" n="你好!/"/></out>)

    assert render(style) =~ ~s(g="default!")
  end

  test "apply-templates evaluates arguments in caller and gives each selected node its position" do
    style =
      sheet("""
      <xsl:template match="r"><out>
        <xsl:apply-templates select="item[position() &gt; 1]">
          <xsl:with-param name="id" select="@id"/>
        </xsl:apply-templates>
      </out></xsl:template>
      <xsl:template match="item">
         <xsl:param name="id"/>
         <n pos="{position()}/{last()}" id="{$id}"><xsl:value-of select="."/></n>
      </xsl:template>
      """)

    input = ~s(<r id="I"><item>ignored</item><item>one</item><item>two</item></r>)

    assert render(style, input) ==
             ~s(<out><n pos="1/2" id="I">one</n><n pos="2/2" id="I">two</n></out>)
  end

  test "node-set variables, stable numeric sort, branching, mixed text and XML escaping" do
    style =
      entry("""
      <xsl:variable name="items" select="/r/i"/>
      <out size="{count($items)}">
        <xsl:for-each select="$items">
          <xsl:sort select="@price" data-type="number" order="descending"/>
          <xsl:if test="position()!=1"><xsl:text> </xsl:text></xsl:if>
          <xsl:choose>
            <xsl:when test="@price &gt; 3"><expensive/></xsl:when>
            <xsl:when test="@price=2"><xsl:value-of select="."/></xsl:when>
            <xsl:otherwise>?</xsl:otherwise>
          </xsl:choose>
        </xsl:for-each>
      </out>
      """)

    input = ~s(<r><i price="2">a&amp;b</i><i/><i price="10"/><i price="2">&lt;</i></r>)
    assert render(style, input) == ~s(<out size="4"><expensive/> a&amp;b &lt; ?</out>)
  end

  test "copy supports identity transform with comments, PI, CDATA, namespace and attribute nodes" do
    style =
      sheet("""
      <xsl:template match="@*|node()">
        <xsl:copy><xsl:apply-templates select="@*|node()"/></xsl:copy>
      </xsl:template>
      """)

    input =
      ~s(<?p before?><r xmlns="urn:t" xmlns:p="urn:p" p:id="1">a<![CDATA[b]]>c<!--d--><e xmlns=""/></r><!--after-->)

    assert render(style, input) == String.replace(input, "<![CDATA[b]]>", "b")
  end

  test "copy-of preserves in-scope namespace bindings for a selected subtree" do
    style = entry(~s(<out xmlns="urn:out"><xsl:copy-of select="/r/x"/></out>))
    input = ~s(<r xmlns:p="urn:p" xmlns:t="urn:t"><x t:type="p:x"><p:a/></x></r>)

    assert render(style, input) ==
             ~s(<out xmlns="urn:out"><x xmlns="" xmlns:p="urn:p" xmlns:t="urn:t" t:type="p:x"><p:a/></x></out>)
  end

  test "result tree fragments can be copied or converted to a string" do
    style =
      entry("""
      <xsl:variable name="tree"><i>A</i><i>B</i></xsl:variable>
      <out text="{$tree}"><xsl:copy-of select="$tree"/></out>
      """)

    assert render(style) == ~s(<out text="AB"><i>A</i><i>B</i></out>)
  end

  test "computed names, attribute template escapes and text-only attributes" do
    style =
      entry("""
      <xsl:processing-instruction name="pi">go</xsl:processing-instruction>
      <xsl:element name="p:{/r/@label}" namespace="urn:test">
        <xsl:attribute name="id" namespace="urn:other"><xsl:value-of select="r/@id"/></xsl:attribute>
        <i x="{{{@id}}}" y="{concat('}', '{')}"/>
        <xsl:comment>hello</xsl:comment>
      </xsl:element>
      """)

    assert render(style, ~s(<r label="out" id="&quot;&amp;"/>)) ==
             ~s(<?pi go?><p:out xmlns:ns1="urn:other" xmlns:p="urn:test" ns1:id="&quot;&amp;"><i x="{}" y="}{"/><!--hello--></p:out>)
  end

  test "strip-space handles xml:space and more specific preserve rules" do
    style =
      sheet("""
      <xsl:strip-space elements="*"/>
      <xsl:preserve-space elements="b"/>
      <xsl:template match="/"><out n="{count(//text())}"/></xsl:template>
      """)

    assert render(style, ~s(<r> <a> </a><b> </b><c xml:space="preserve"> </c> </r>)) ==
             ~s(<out n="2"/>)
  end

  test "reject malformed and unsupported constructs without loading external resources" do
    for style <- [
          "<r/>",
          sheet(~s(<xsl:include href="file:///etc/passwd"/>)),
          sheet(~s(<xsl:import href="https://invalid.example/"/>)),
          sheet(~s(<xsl:output method="html"/>)),
          sheet(~s(<xsl:template match="parent::x"/>)),
          sheet(~s(<xsl:template match="a" priority="NaN"/>)),
          sheet(~s(<xsl:template match="q:not-bound"/>)),
          sheet(~s(<xsl:variable name="a" select="$a"/>)),
          entry(~s(<xsl:value-of select="$unknown"/>)),
          entry(~S|<xsl:value-of select="document('https://invalid.example/')"/>|),
          entry(~s(<xsl:text disable-output-escaping="yes">&lt;raw/&gt;</xsl:text>)),
          entry(~s(<xsl:call-template name="missing"/>)),
          entry(~s(<xsl:if test="1"><xsl:variable name="x"/></xsl:if><r a="{$x}"/>)),
          entry(~s(<xsl:choose><xsl:otherwise/></xsl:choose>)),
          entry(~s(<a v="{x"/>)),
          entry(~s(<a v="}"/>)),
          entry(~s(<a v="{}"/>))
        ] do
      assert {:error, [%Formata.Error{format: :xml}]} = XSLT.compile(style)
    end
  end

  test "validate result and reject late or invalid nodes" do
    for body <- [
          "<a/><b/>",
          "text",
          "<r/>text",
          "<r>text<xsl:attribute name=\"a\"/></r>",
          ~s(<xsl:element name="1bad"/>),
          ~s(<xsl:element name="q:name"/>),
          ~s(<xsl:attribute name="a"/>),
          ~s(<r><xsl:comment>--</xsl:comment></r>),
          ~s(<r><xsl:attribute name="xmlns">bad</xsl:attribute></r>)
        ] do
      assert {:error, [%Formata.Error{}]} = XSLT.transform("<r/>", entry(body))
    end
  end

  test "operation, recursion, output and XPath limits cross template boundaries" do
    style =
      sheet(
        ~s(<xsl:template name="loop" match="/"><xsl:call-template name="loop"/></xsl:template>)
      )

    assert {:error, [%{code: :limit_exceeded, details: %{limit: :max_template_depth}}]} =
             XSLT.transform("<r/>", style, max_template_depth: 3)

    compiled =
      entry(~s(<out><xsl:for-each select="r/i"><xsl:value-of select="."/></xsl:for-each></out>))

    for opts <- [
          [max_output_bytes: 5],
          [max_operations: 20],
          [max_string_bytes: 2],
          [max_index_nodes: 4]
        ] do
      assert {:error, [%{code: :limit_exceeded}]} =
               XSLT.transform("<r><i>abcd</i><i>abcd</i></r>", compiled, opts)
    end
  end

  test "CDATA boundaries never split logical text when stripping whitespace" do
    style =
      sheet("""
      <xsl:strip-space elements="*"/>
      <xsl:template match="/"><out><xsl:value-of select="r"/>A<![CDATA[ ]]>B</out></xsl:template>
      """)

    assert render(style, "<r>1<![CDATA[ ]]>2<i> <![CDATA[ ]]></i></r>") == "<out>1 2A B</out>"
  end

  test "secondary keys use the original position before any sorting" do
    style =
      entry("""
      <out><xsl:for-each select="r/i">
        <xsl:sort select="@group"/>
        <xsl:sort select="position()" data-type="number" order="descending"/>
        <xsl:value-of select="."/>
      </xsl:for-each></out>
      """)

    input = ~s(<r><i group="b">1</i><i group="a">2</i><i group="b">3</i><i group="a">4</i></r>)
    assert render(style, input) == "<out>4231</out>"
  end

  test "scope for copied attributes and literal results with conflicting bindings" do
    style = entry(~s(<p:out xmlns:p="urn:dest"><xsl:copy-of select="r/@*"/></p:out>))
    out = render(style, ~s(<r xmlns:p="urn:source" p:id="ok"/>))
    assert {:ok, doc} = XML.decode(out)
    assert doc.root.name.uri == "urn:dest"
    assert XML.attribute(doc, {"urn:source", "id"}) == "ok"
  end

  test "global parameter names are expanded QNames and values retain XPath types" do
    style =
      sheet(
        """
        <xsl:param name="p:id"/>
        <xsl:param name="flag" select="false()"/>
        <xsl:template match="/">
          <out><xsl:if test="$flag"><xsl:value-of select="$p:id+1"/></xsl:if></out>
        </xsl:template>
        """,
        ~s(xmlns:p="urn:p" exclude-result-prefixes="p")
      )

    assert render(style, "<r/>", params: %{{"urn:p", "id"} => 4, "flag" => true}) ==
             "<out>5</out>"

    assert render(style) == "<out/>"
  end

  test "copying a document preserves processing instructions, comments and escaped text" do
    source = ~s(<?go test?><r>a&amp;b</r><!--after-->)
    assert render(entry(~s(<xsl:copy-of select="/"/>)), source) == source
  end

  test "computed attributes replace existing values by expanded name" do
    style =
      entry("""
      <out a="old" b="ok"><xsl:if test="/r"><xsl:attribute name="a">new</xsl:attribute></xsl:if></out>
      """)

    assert render(style) == ~s(<out a="new" b="ok"/>)
  end

  test "invalid inputs and invalid options return structured errors" do
    style = entry("<out/>")

    for source <- [
          nil,
          %{},
          "<!DOCTYPE r><r/>",
          "<broken>",
          %XML.Element{name: %XML.Name{local: "1bad"}}
        ] do
      assert {:error, [%Formata.Error{}]} = XSLT.transform(source, style)
    end

    for opts <- [
          nil,
          %{},
          [max_operations: 1, max_operations: 2],
          [max_nodes: -1],
          [params: %{a: "a"}],
          [params: %{"x" => ["not a scalar"]}],
          [params: %{"x" => <<255>>}],
          [params: %{"x" => 1, {nil, "x"} => 2}],
          [resolver: fn _ -> raise "unexpected fetch" end]
        ] do
      assert {:error, [%Formata.Error{}]} = XSLT.transform("<r/>", style, opts)
    end
  end

  test "result serialization enforces the escaped byte count even for document output" do
    style = entry("<out>&amp;</out>")
    assert {:ok, "<out>&amp;</out>"} = XSLT.transform("<r/>", style, max_output_bytes: 16)

    assert {:error, [%{code: :limit_exceeded}]} =
             XSLT.transform_to_document("<r/>", style, max_output_bytes: 15)
  end

  test "local bindings inside a global fragment do not create false dependency cycles" do
    style =
      sheet("""
      <xsl:variable name="x">
        <xsl:variable name="x" select="'inner'"/>
        <xsl:value-of select="$x"/>
      </xsl:variable>
      <xsl:template match="/"><out><xsl:value-of select="$x"/></out></xsl:template>
      """)

    assert render(style) == "<out>inner</out>"
  end

  test "a fragment has a root even with no text, but an empty binding is a string" do
    style =
      entry("""
      <xsl:variable name="f"><a/></xsl:variable>
      <xsl:variable name="empty"/>
      <xsl:variable name="n"><b>12</b></xsl:variable>
      <xsl:variable name="alias" select="$f"/>
      <out ok="{boolean($f)}" eq="{$f = true()}" str="{$f = ''}"
           empty="{boolean($empty)}" calc="{$n + 1}" pred="{count(r[$alias])}">
        <xsl:if test="$f"><xsl:copy-of select="$alias"/></xsl:if>
      </out>
      """)

    assert render(style) ==
             ~s(<out ok="true" eq="true" str="true" empty="false" calc="13" pred="1"><a/></out>)
  end
end
