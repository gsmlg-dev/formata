defmodule Formata.XML.XSLT.ConformanceTest do
  use ExUnit.Case, async: true

  alias Formata.XML
  alias Formata.XML.{Comment, Element, ProcessingInstruction, XSLT}

  @python System.get_env("FORMATA_XPATH_REFERENCE_PYTHON") || System.find_executable("python3")
  unless @python &&
           match?(
             {_, 0},
             System.cmd(@python, ["-I", "-c", "from lxml import etree"], stderr_to_stdout: true)
           ) do
    @tag skip: "install test-only lxml for independent XSLT checks"
  end

  @tag :python
  test "compare XML results with libxslt across patterns, sorting, copying and bindings" do
    sheets = Enum.map(patterns() ++ selections() ++ copies(), &sheet/1)
    inputs = Enum.map([1, 2, 3, 4, 9, 14, 22], &source/1)

    script = ~S"""
    import json, sys
    from lxml import etree
    styles, sources = json.loads(sys.argv[1])
    documents = [etree.fromstring(s.encode()) for s in sources]
    for source in styles:
        transform = etree.XSLT(etree.fromstring(source.encode()),
                               access_control=etree.XSLTAccessControl.DENY_ALL)
        print(json.dumps([str(transform(doc)) for doc in documents]))
    """

    {out, status} =
      System.cmd(@python, ["-I", "-c", script, JSON.encode!([sheets, inputs])],
        stderr_to_stdout: true
      )

    assert status == 0, out
    rows = String.split(out, "\n", trim: true)
    assert length(rows) == length(sheets)

    for {style, row} <- Enum.zip(sheets, rows) do
      assert {:ok, program} = XSLT.compile(style)
      expected = JSON.decode!(row)
      assert length(expected) == length(inputs)

      for {source, reference} <- Enum.zip(inputs, expected) do
        assert {:ok, want} = XML.decode(reference)
        assert {:ok, actual} = XSLT.transform_to_document(source, program)
        assert tree(actual.root) == tree(want.root), "#{style}\n#{source}\n#{reference}"
      end
    end
  end

  # Compare expanded names and content, ignoring attribute ordering and
  # serializer choices such as quoting, empty tags and prefix spelling.
  defp tree(%Element{name: n, attributes: attrs, children: children}) do
    values = Map.new(attrs, &{{&1.name.uri, &1.name.local}, &1.value})
    {{n.uri, n.local}, values, Enum.map(children, &tree/1)}
  end

  defp tree(%Comment{} = c), do: c
  defp tree(%ProcessingInstruction{} = pi), do: pi
  defp tree(text) when is_binary(text), do: text

  defp source(n) do
    items =
      for i <- 0..(n - 1), into: "" do
        tag = elem({"i", "j", "p:k", "i", "p:k"}, rem(i, 5))
        ~s(<#{tag} n="#{rem(i, 7)}" z="#{rem(i, 2)}">#{i}<![CDATA[ ]]></#{tag}>)
      end

    ~s(<r xmlns:p="urn:x" id="X">#{items}<!--note--><?q a?></r>)
  end

  defp sheet(body) do
    """
    <xsl:stylesheet version="1.0" xmlns:xsl="http://www.w3.org/1999/XSL/Transform"
        xmlns:p="urn:x" exclude-result-prefixes="p">
      <xsl:output omit-xml-declaration="yes"/>
      #{body}
    </xsl:stylesheet>
    """
  end

  defp patterns do
    matches = [
      "i",
      "i|j",
      "*",
      "p:*",
      "i[1]",
      "i[2]",
      "j[last()]",
      "i[not(position()=1)]",
      "i[1] | *",
      "r/*",
      "r//i",
      "/r/i",
      "node()",
      "comment()|processing-instruction()",
      "r/i[@n>1]",
      "r/i[1] | p:k[2]",
      "r//node()",
      "r/*[last()]",
      "i[@n='1']",
      "i[@n] | j",
      "i | p:k | j",
      "text()"
    ]

    for pattern <- matches, priority <- ["", ~s(priority="0.3"), ~s(priority="-0.4")] do
      """
      <xsl:template match="/"><out><xsl:apply-templates select="r/node()"/></out></xsl:template>
      <xsl:template match="i"><item/></xsl:template>
      <xsl:template match="j" priority="0.25"><j/></xsl:template>
      <xsl:template match="#{pattern}" #{priority}>
        <found pos="{position()}" last="{last()}" name="{name()}"/>
      </xsl:template>
      """
    end
  end

  defp selections do
    paths = [
      "r/i",
      "r/*",
      "r/*[position() mod 2=1]",
      "//p:k",
      "r/*[1]/following-sibling::*",
      "r/*[2]/preceding-sibling::*",
      "r/i|r/p:k",
      "//j[@n>1]",
      "r/*[last()]"
    ]

    keys = [
      "",
      ~s(<xsl:sort select="@z"/>),
      ~s(<xsl:sort select="@n" order="descending" data-type="number"/>)
    ]

    # Use the text value as a secondary key across engines. The
    # position() case has its own test because libxslt and the JDK disagree.
    for path <- paths,
        first <- keys,
        second <- ["", ~s(<xsl:sort select="." order="descending" data-type="number"/>)] do
      """
      <xsl:template match="/"><out><xsl:for-each select="#{path}">
        #{first}#{second}
        <item pos="{position()}/{last()}"><xsl:value-of select="."/></item>
      </xsl:for-each></out></xsl:template>
      """
    end
  end

  defp copies do
    selections = [
      "/",
      "r",
      "r/node()",
      "r/i",
      "r/p:k",
      "r/@id",
      "r/*[@n>2]/text()",
      "r/i[2]/@n",
      "r/i|r/j",
      "r/comment() | r/processing-instruction()"
    ]

    copy =
      for expr <- selections do
        ~s(<xsl:template match="/"><out><xsl:copy-of select="#{expr}"/></out></xsl:template>)
      end

    copy ++
      [
        ~s|<xsl:template match="/"><out><xsl:apply-templates mode="m"/></out></xsl:template>
         <xsl:template match="i" mode="m"><i/></xsl:template>|,
        ~s|<xsl:strip-space elements="*"/>
         <xsl:template match="/"><out><xsl:value-of select="/"/></out></xsl:template>|,
        ~s|<xsl:template match="/"><xsl:variable name="x"><xsl:copy-of select="r/i"/></xsl:variable>
         <out><xsl:value-of select="$x"/><xsl:copy-of select="$x"/></out></xsl:template>|,
        ~s|<xsl:template match="/"><xsl:variable name="v" select="r/*"/><out n="{count($v)}">
         <xsl:for-each select="$v"><xsl:element name="{name()}"><xsl:copy-of select="@*"/>
         </xsl:element></xsl:for-each></out></xsl:template>|,
        ~s[<xsl:template match="@*|node()"><xsl:copy><xsl:apply-templates select="@*|node()"/>
         </xsl:copy></xsl:template>]
      ]
  end
end
