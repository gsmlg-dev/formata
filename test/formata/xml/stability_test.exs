defmodule Formata.XML.StabilityTest do
  use ExUnit.Case, async: true
  alias Formata.{Error, Schema, XML}
  alias Formata.XML.{Stream, XPath, XSLT}

  @sheet """
  <xsl:stylesheet xmlns:xsl="http://www.w3.org/1999/XSL/Transform" version="1.0">
    <xsl:key name="k" match="i|r/i" use="@v"/>
    <xsl:key name="k" match="i" use="@v"/>
    <xsl:output method="text"/>
    <xsl:template match="/"><xsl:value-of select="count(key('k',r/i/@v))"/></xsl:template>
  </xsl:stylesheet>
  """

  test "bounded deterministic mutations of XML and its dependent languages" do
    assert :ok = Formata.XMLFuzz.run(1900, 50)
  end

  test "source namespaces are indexed only for copy operations and namespace axes" do
    xml = "<r xmlns:p='urn:p' xmlns:b='urn:b'><i v='x'/></r>"
    assert {:ok, "1"} = XML.transform(xml, @sheet, max_index_nodes: 4)

    for expression <- ["count(r/i/namespace::*)", "count(r/i[namespace::p]/namespace::*)"] do
      sheet = String.replace(@sheet, "count(key('k',r/i/@v))", expression)
      assert {:ok, "3"} = XML.transform(xml, sheet)

      assert {:error, [%Error{code: :limit_exceeded}]} =
               XML.transform(xml, sheet, max_index_nodes: 4)
    end
  end

  test "globals, keys, named templates and attribute sets can inspect the namespace axis" do
    xml = "<r xmlns:p='urn:p'><i/></r>"

    sheet = """
    <xsl:stylesheet xmlns:xsl="http://www.w3.org/1999/XSL/Transform" version="1.0">
      <xsl:output omit-xml-declaration="yes"/>
      REPLACE
      <xsl:template match="/">BODY</xsl:template>
    </xsl:stylesheet>
    """

    for {decl, body} <- [
          {~s|<xsl:variable name="x" select="r/i/namespace::p"/>|, ~s|<z v="{$x}"/>|},
          {~s|<xsl:key name="k" match="i" use="namespace::p"/>|,
           ~s|<z v="{key('k','urn:p')/../@v}"/>|},
          {~s|<xsl:template name="t"><z v="{r/namespace::p}"/></xsl:template>|,
           ~s|<xsl:call-template name="t"/>|},
          {~s|<xsl:attribute-set name="s"><xsl:attribute name="v"><xsl:value-of select="r/namespace::p"/></xsl:attribute></xsl:attribute-set>|,
           ~s|<z xsl:use-attribute-sets="s"/>|}
        ] do
      style = sheet |> String.replace("REPLACE", decl) |> String.replace("BODY", body)

      assert {:ok, ~s|<z v="urn:p"/>|} =
               XML.transform(String.replace(xml, "<r ", "<r v='urn:p' "), style)
    end
  end

  test "key limits charge unique associations and value payload separately per invocation" do
    {:ok, program} = XSLT.compile(@sheet)
    xml = "<r><i v='雪'/><i v='雪'/><i v='x'/></r>"
    assert {:ok, "3"} = XML.transform(xml, program, max_key_entries: 3, max_key_bytes: 4)

    for {key, n} <- [max_key_entries: 2, max_key_bytes: 3] do
      assert {:error,
              [%Error{code: :limit_exceeded, details: %{limit: ^key, max: ^n, actual: actual}}]} =
               XML.transform(xml, program, [{key, n}])

      assert actual == n + 1
      assert {:error, [%Error{code: :invalid_option}]} = XML.transform(xml, program, [{key, 0}])
    end

    assert {:ok, "1"} =
             XML.transform("<r><i v='a'/></r>", program, max_key_entries: 1, max_key_bytes: 1)
  end

  test "key budgets span declarations with different names" do
    sheet = String.replace(@sheet, ~s|name="k" match="i"|, ~s|name="k2" match="i"|)

    for key <- [:max_key_entries, :max_key_bytes] do
      assert {:error, [%Error{code: :limit_exceeded, details: %{limit: ^key}}]} =
               XML.transform("<r><i v='a'/></r>", sheet, [{key, 1}])
    end
  end

  test "resolver exceptions and throws produce structured diagnostics without leaking the payload" do
    sheet =
      ~s|<xsl:stylesheet xmlns:xsl="http://www.w3.org/1999/XSL/Transform" version="1.0"><xsl:include href="base.xsl"/></xsl:stylesheet>|

    for {resolver, kind} <- [
          {fn _ -> raise "sensitive" end, RuntimeError},
          {fn _ -> throw("sensitive") end, :throw}
        ] do
      assert {:error, [%Error{code: :resolution_failed, details: %{reason: ^kind}} = error]} =
               XSLT.compile(sheet, resolver: resolver)

      refute inspect(error) =~ "sensitive"
    end
  end

  test "overlapping resource options are rejected by every XML entry point" do
    opts = [max_bytes: 1, max_bytes: 1000]
    {:ok, doc} = XML.decode("<r/>")

    for result <- [
          XML.decode("<r/>", opts),
          XML.encode(doc, opts),
          XML.to_map(doc, opts),
          XML.canonicalize(doc, opts),
          Stream.new(opts),
          Stream.new(max_token_bytes: 2, max_token_bytes: 5),
          XPath.compile("//r", opts),
          XSLT.compile(@sheet, opts),
          Schema.xml_schema("<r/>", opts),
          Schema.XMLInference.infer(doc, opts)
        ] do
      assert {:error, [%Error{code: :invalid_option} | _]} = result
    end
  end
end
