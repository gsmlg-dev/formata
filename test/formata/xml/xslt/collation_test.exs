defmodule Formata.XML.XSLT.CollationTest do
  use ExUnit.Case, async: true
  alias Formata.XML.XSLT

  defp sheet(body) do
    """
    <xsl:stylesheet version="1.0" xmlns:xsl="http://www.w3.org/1999/XSL/Transform">
      <xsl:output method="text"/>
      <xsl:template match="/">#{body}</xsl:template>
    </xsl:stylesheet>
    """
  end

  defp sort(words, attrs \\ "", opts \\ []) do
    source = "<r>" <> Enum.map_join(words, &"<v>#{&1}</v>") <> "</r>"

    program =
      sheet("""
      <xsl:for-each select="r/v">
        <xsl:sort #{attrs}/>
        <xsl:value-of select="."/><xsl:text>|</xsl:text>
      </xsl:for-each>
      """)

    XSLT.transform(source, program, Keyword.put_new(opts, :compatibility, :xalan))
  end

  test "lexicographic, accent and case weights apply to the entire string" do
    keys = ["Zulu", "aardvark", "Aardvark", "Écho", "eagle", "Echo", "echo"]
    assert {:ok, "aardvark|Aardvark|eagle|echo|Echo|Écho|Zulu|"} = sort(keys)

    assert {:ok, "Aardvark|aardvark|eagle|Echo|echo|Écho|Zulu|"} =
             sort(keys, ~s(case-order="upper-first" lang="en-US"))

    assert {:ok, "Aardvark|Echo|Zulu|aardvark|eagle|echo|Écho|"} =
             sort(keys, "", compatibility: :strict)
  end

  test "whitespace and hyphens break ties after primary letters and punctuation" do
    assert {:ok, "a!b|ab|ab |a b|a-b|abc|ac|"} =
             sort(["ac", "a b", "ab ", "a!b", "ab", "abc", "a-b"])
  end

  test "Polish and Russian tailor primary letters, including decomposed spellings" do
    assert {:ok, "az|ą|b|l|Ł|m|z|Ź|Ż|"} =
             sort(~w(Ż Ź m Ł l z ą b az), ~s(lang="PL-pl"))

    assert {:ok, "ея|е\u0308|ё|Ё|ж|ия|й|к|"} =
             sort(~w(к ея ж й е\u0308 Ё ё ия), ~s(lang="ru-RU"))
  end

  test "canonical ties preserve input order, even when descending" do
    assert {:ok, "z|e\u0301|é|a|"} = sort(["e\u0301", "a", "z", "é"], ~s(order="descending"))
    assert {:ok, "x|2|10|"} = sort(~w(10 x 2), ~s(data-type="number" lang="pl"))
  end

  test "normalized sort strings consume the shared string budget" do
    assert {:error, [%{code: :limit_exceeded, details: %{limit: :max_string_bytes, actual: 6}}]} =
             sort(["éé"], "", max_string_bytes: 4)
  end

  test "single numbering can include a matching from boundary only in Xalan mode" do
    sheet =
      sheet("""
      <xsl:for-each select="//v">
        <xsl:number from="section" count="part|section" format="[1]"/>
      </xsl:for-each>
      """)

    xml = "<doc><section/><section><v/><part><v/></part></section></doc>"
    assert {:ok, "[2][1]"} = XSLT.transform(xml, sheet, compatibility: :xalan)
    assert {:ok, "[1]"} = XSLT.transform(xml, sheet)
  end

  test "Greek alphabetic numbering handles rollover and both lowercase sigmas" do
    sheet =
      sheet("""
      <xsl:for-each select="r/v">
        <xsl:number value="." format="α" letter-value="alphabetic"/>
      </xsl:for-each>
      <xsl:number value="25" format="Α" letter-value="alphabetic"/>
      """)

    xml = "<r><v>18</v><v>19</v><v>25</v><v>26</v></r>"
    assert {:ok, "ςσωααΑΑ"} = XSLT.transform(xml, sheet, compatibility: :xalan)
    assert {:ok, "1819252625"} = XSLT.transform(xml, sheet)
  end
end
