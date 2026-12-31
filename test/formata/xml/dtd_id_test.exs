defmodule Formata.XML.DTDIDTest do
  use ExUnit.Case, async: true

  alias Formata.XML
  alias Formata.XML.{XPath, XSLT}

  defp document(declarations, body) do
    {:ok, doc} = XML.decode("<!DOCTYPE r [" <> declarations <> "]>" <> body, dtd: :internal)
    doc
  end

  test "id() uses the lexical element and attribute names from each ATTLIST" do
    declarations = "<!ATTLIST p:i p:k ID #IMPLIED>"

    doc =
      document(declarations, """
      <r xmlns:p="urn:example" xmlns:q="urn:example">
        <p:i p:k="first">1</p:i>
        <q:i p:k="second">2</q:i>
        <p:i q:k="third">3</p:i>
        <p:j p:k="fourth">4</p:j>
        <p:i p:k="first">5</p:i>
        <p:i xmlns:p="urn:other" p:k="last">6</p:i>
      </r>
      """)

    query = "id('first second third fourth last')/text()"
    assert {:ok, ["1", "6"]} = XML.xpath(doc, query)
    assert {:ok, []} = XML.xpath(doc.root, query)
    assert {:ok, compiled} = XPath.compile(query)

    for ns <- [true, false] do
      assert {:ok, prepared} = XPath.prepare(doc, namespace_nodes: ns)
      assert {:ok, ["1", "6"]} = XML.xpath(prepared, compiled)
    end

    assert {:ok, ["1", "2", "3", "4", "6"]} =
             XML.xpath(doc, query, id_attributes: [{"urn:example", "k"}])
  end

  test "the first attribute definition wins without suppressing xml:id or explicit IDs" do
    doc =
      document(
        """
        <!ATTLIST i a CDATA #IMPLIED b ID #IMPLIED>
        <!ATTLIST i a ID #IMPLIED b CDATA #IMPLIED>
        """,
        """
        <r><i a="a">A</i><i b="  b  ">B</i><i xml:id="x">X</i><i b="1">invalid</i></r>
        """
      )

    query = "id('a b x 1')/text()"
    assert {:ok, ["B", "X"]} = XML.xpath(doc, query)
    assert {:ok, ctx} = XPath.prepare(doc, id_attributes: ["a"])
    assert {:ok, ["A", "B", "X"]} = XML.xpath(ctx, query)
    assert {:ok, ["B", "X"]} = XML.xpath(doc, query)
  end

  test "XSLT resolves IDs using the type declarations of the current document" do
    src = document("<!ATTLIST i a ID #REQUIRED>", "<r><i a='x'>main</i></r>")

    ext =
      document("<!ATTLIST i b ID #REQUIRED>", "<r><i b='x'>external</i><i a='z'>hidden</i></r>")

    style = """
    <xsl:stylesheet version="1.0" xmlns:xsl="http://www.w3.org/1999/XSL/Transform">
      <xsl:output method="text"/>
      <xsl:template match="/">
        <xsl:value-of select="id('x')"/>
        <xsl:for-each select="document('ext.xml')">
          <xsl:value-of select="id('x')"/>
          <xsl:value-of select="id('z')"/>
        </xsl:for-each>
        <xsl:value-of select="id('x')"/>
        <xsl:value-of select="document('ext.xml#x')"/>
        <xsl:value-of select="document('ext.xml#z')"/>
      </xsl:template>
    </xsl:stylesheet>
    """

    resolver = fn %{uri: "ext.xml"} -> {:ok, ext} end
    assert {:ok, program} = XSLT.compile(style)

    assert {:ok, "mainexternalmainexternal"} =
             XML.transform(src, program, document_resolver: resolver)

    assert {:ok, "externalexternal"} =
             XML.transform(src.root, program, document_resolver: resolver)
  end

  test "indexing the declarations shares the XPath operation budget" do
    doc = document("<!ATTLIST i a ID #IMPLIED b IDREF #IMPLIED>", "<r/>")

    assert {:error, [%{code: :limit_exceeded, details: %{limit: :max_operations}}]} =
             XPath.prepare(doc, max_operations: 1)

    assert {:ok, _} = XPath.prepare(doc, max_operations: 2)
  end

  test "malformed DTD metadata fails cleanly" do
    doc = document("<!ATTLIST i a ID #IMPLIED>", "<r/>")
    [attr] = doc.doctype.declarations

    for declarations <- [
          false,
          [:bad],
          [attr | :bad],
          [%{attr | name: nil}],
          [%{attr | element: "a::b"}]
        ] do
      bad = %{doc | doctype: %{doc.doctype | declarations: declarations}}
      assert {:error, [%{code: :invalid_context}]} = XPath.prepare(bad)
      assert {:error, [%{code: :invalid_context}]} = XML.xpath(bad, "id('a')")
    end
  end
end
