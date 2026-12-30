defmodule Formata.XML.XSLT.ModulesTest do
  use ExUnit.Case, async: true
  alias Formata.XML.XSLT

  defp style(body),
    do:
      ~s(<xsl:stylesheet xmlns:xsl="http://www.w3.org/1999/XSL/Transform" version="1.0">#{body}</xsl:stylesheet>)

  defp opts(files),
    do: [
      base_uri: "s/main.xsl",
      resolver: fn %{uri: uri} ->
        send(self(), {:resolve, uri})

        case Map.fetch(files, uri) do
          {:ok, source} -> {:ok, source}
          :error -> {:error, :missing}
        end
      end
    ]

  test "include is inline, import overrides priority, and apply-imports visits only its own subtree" do
    main =
      style("""
      <xsl:import href="a.xsl"/>
      <xsl:import href="sub/b.xsl"/>
      <xsl:include href="inc.xsl"/>
      <xsl:output omit-xml-declaration="yes"/>
      <xsl:template match="/"><out><xsl:apply-templates/></out></xsl:template>
      <xsl:template match="r" priority="-999"><xsl:value-of select="$v"/><xsl:apply-imports/></xsl:template>
      """)

    files = %{
      "s/a.xsl" => style(~s(<xsl:template match="r" priority="900">WRONG</xsl:template>)),
      "s/sub/b.xsl" =>
        style(
          ~s(<xsl:import href="../base.xsl"/><xsl:variable name="v" select="0"/><xsl:template match="r">b<xsl:apply-imports/></xsl:template>)
        ),
      "s/base.xsl" => style(~s(<xsl:template match="r">c<xsl:apply-imports/></xsl:template>)),
      "s/inc.xsl" => style(~s(<xsl:variable name="v" select="1"/>))
    }

    assert {:ok, p} = XSLT.compile(main, opts(files))
    for {uri, _} <- files, do: assert_received({:resolve, ^uri})
    assert {:ok, "<out>1bctext</out>"} = XSLT.transform("<r>text</r>", p)
    refute_received {:resolve, _}
  end

  test "imports and includes require explicit resolution and respect aggregate limits" do
    inc = style(~s(<xsl:include href="dep.xsl"/>))
    part = style(~s(<xsl:template match="/"><ok/></xsl:template>))
    args = opts(%{"s/dep.xsl" => part})
    assert {:error, [%{code: :resolution_failed}]} = XSLT.compile(inc)
    assert {:error, [%{code: :resolution_failed}]} = XSLT.compile(inc, opts(%{}))
    assert {:error, [%{code: :module_cycle}]} = XSLT.compile(inc, opts(%{"s/dep.xsl" => inc}))
    assert {:error, [%{code: :limit_exceeded}]} = XSLT.compile(inc, [max_documents: 1] ++ args)

    assert {:error, [%{code: :limit_exceeded}]} =
             XSLT.compile(inc, [max_bytes: byte_size(inc) + byte_size(part) - 1] ++ args)

    assert {:ok, _} =
             XSLT.compile(
               inc,
               [max_documents: 2, max_bytes: byte_size(inc) + byte_size(part)] ++ args
             )

    for dep <- ["<broken>", "<!DOCTYPE r><r/>", "<r/>"] do
      assert {:error, [_]} = XSLT.compile(inc, opts(%{"s/dep.xsl" => dep}))
    end

    assert {:ok, _} = XSLT.compile(part, resolver: fn _ -> flunk("unexpected fetch") end)
  end

  test "duplicates at the same rank and late imports fail" do
    var = ~s(<xsl:variable name="v" select="1"/>)

    for directive <- ["include", "import"] do
      main = style(var <> ~s(<xsl:#{directive} href="d"/>))

      assert {:error, [%{code: :invalid_stylesheet}]} =
               XSLT.compile(main, opts(%{"s/d" => style(var)}))
    end
  end

  test "multi-valued keys combine declarations and preserve document order, with new indexes per transformation" do
    sheet =
      style("""
      <xsl:key name="a:k" xmlns:a="urn:keys" match="prod" use="tag"/>
      <xsl:key name="a:k" xmlns:a="urn:keys" match="other" use="@id"/>
      <xsl:output omit-xml-declaration="yes"/>
      <xsl:template match="/" xmlns:b="urn:keys">
        <out xsl:exclude-result-prefixes="b"><xsl:apply-templates select="key('b:k',r/q)"/></out>
      </xsl:template>
      <xsl:template match="key('z:k','a')" xmlns:z="urn:keys"><xsl:value-of select="@id"/></xsl:template>
      <xsl:template match="prod">-</xsl:template>
      """)

    assert {:ok, p} = XSLT.compile(sheet)

    xml =
      "<r><prod id='1'><tag>a</tag><tag>b</tag></prod><other id='a'/><prod id='2'><tag>b</tag></prod><q>b</q><q>a</q></r>"

    assert {:ok, "<out>1a-</out>"} = XSLT.transform(xml, p)
    assert {:ok, "<out/>"} = XSLT.transform("<r><q>a</q></r>", p)
    assert {:error, [%{code: :limit_exceeded}]} = XSLT.transform(xml, p, max_operations: 10)
  end

  test "current node persists in predicates, key and current stay outside standalone XPath" do
    sheet =
      style("""
      <xsl:output omit-xml-declaration="yes"/>
      <xsl:template match="r"><out><xsl:value-of select="n[@id=current()/@ref]"/></out></xsl:template>
      """)

    assert {:ok, "<out>B</out>"} =
             XSLT.transform("<r ref='b'><n id='a'>A</n><n id='b'>B</n></r>", sheet)

    for expr <- ["$v", "key('k','a')"] do
      assert {:error, [_]} = XSLT.compile(style(~s(<xsl:key name="k" match="n" use="#{expr}"/>)))
    end

    for expr <- ["current()", "key('k','a')"],
        do: assert({:error, [_]} = Formata.XML.XPath.compile(expr))
  end
end
