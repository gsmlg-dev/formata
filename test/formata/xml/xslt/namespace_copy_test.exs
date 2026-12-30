defmodule Formata.XML.XSLT.NamespaceCopyTest do
  use ExUnit.Case, async: true
  alias Formata.XML
  alias Formata.XML.XSLT

  defp sheet(body) do
    """
    <xsl:stylesheet xmlns:xsl="http://www.w3.org/1999/XSL/Transform" version="1.0">
      <xsl:output omit-xml-declaration="yes"/>
      <xsl:template match="/">#{body}</xsl:template>
    </xsl:stylesheet>
    """
  end

  test "copy and copy-of merge inherited and local source bindings before attributes" do
    source = ~s(<r xmlns:a="urn:a"><i xmlns:b="urn:b" b:x="ok"/></r>)

    for operation <- [
          ~s(<xsl:for-each select="r/i/namespace::*"><xsl:copy/></xsl:for-each>),
          ~s(<xsl:copy-of select="r/i/namespace::*"/>)
        ] do
      program =
        sheet("""
          <out>
            #{operation}
            <xsl:copy-of select="r/namespace::*"/>
            <xsl:copy-of select="r/i/@*"/>
          </out>
        """)

      assert {:ok, ~s(<out xmlns:a="urn:a" xmlns:b="urn:b" b:x="ok"/>)} =
               XML.transform(source, program)
    end
  end

  test "a copied default namespace binds a prefixed element's scope without renaming children" do
    source = ~s(<r xmlns="urn:default"/>)

    program =
      sheet("""
        <a:out xmlns:a="urn:a" xmlns="">
          <xsl:copy-of select="*/namespace::*"/>
          <child/>
        </a:out>
      """)

    assert {:ok, doc} = XSLT.transform_to_document(source, program)
    assert doc.root.namespaces == %{nil => "urn:default", "a" => "urn:a"}
    assert doc.root.name.uri == "urn:a"
    assert [child] = doc.root.children
    assert child.name.uri == nil
    assert child.namespaces == %{nil => ""}
    assert {:ok, bytes} = XML.encode(doc)
    assert {:ok, ^doc} = XML.decode(bytes)
  end

  test "copying may shadow inherited bindings on a computed element and stays local" do
    source = ~s(<r xmlns:p="urn:new"/>)

    program =
      sheet("""
        <out xmlns:p="urn:old">
          <xsl:element name="item">
            <xsl:copy-of select="r/namespace::p"/>
            <xsl:attribute name="key" namespace="urn:new">v</xsl:attribute>
          </xsl:element>
          <p:unchanged/>
        </out>
      """)

    assert {:ok,
            ~s(<out xmlns:p="urn:old"><item xmlns:p="urn:new" p:key="v"/><p:unchanged/></out>)} =
             XML.transform(source, program)
  end

  test "a copied binding cannot change an expanded name or replace an existing namespace" do
    source = ~s(<r xmlns:p="urn:old"><i xmlns:p="urn:new"/></r>)
    copy = ~s(<xsl:copy-of select="r/i/namespace::p"/>)

    for body <- [
          ~s(<p:out xmlns:p="urn:old">#{copy}</p:out>),
          ~s(<out xmlns:p="urn:old"><item>#{copy}</item></out>),
          ~s(<out xmlns:p="urn:old"><xsl:element name="p:item">#{copy}</xsl:element></out>),
          ~s(<out xmlns:p="urn:old"><xsl:element name="item"><xsl:copy-of select="r/namespace::p"/>#{copy}</xsl:element></out>)
        ] do
      assert {:error, [%{code: :invalid_namespace}]} = XML.transform(source, sheet(body))
    end

    assert {:error, [%{code: :invalid_namespace}]} =
             XML.transform(
               ~s(<r xmlns="urn:source"/>),
               sheet(~s(<out><xsl:copy-of select="*/namespace::*"/></out>))
             )
  end

  test "namespace copies require an open result element before attributes or child nodes" do
    copy = ~s(<xsl:copy-of select="r/namespace::p"/>)

    for body <- [
          copy,
          ~s(<out a="v">#{copy}</out>),
          "<out>text#{copy}</out>",
          "<out><child/>#{copy}</out>",
          ~s(<xsl:variable name="v">#{copy}</xsl:variable><out/>)
        ] do
      assert {:error, [%{code: :late_namespace}]} =
               XML.transform(~s(<r xmlns:p="urn:p"/>), sheet(body))
    end
  end

  test "declarations count against output bytes and attribute limits once" do
    source = ~s(<r xmlns:p="urn:p"><i xmlns:q="urn:q"/></r>)

    body =
      ~s(<out><xsl:copy-of select="r/i/namespace::*"/><xsl:copy-of select="r/namespace::*"/></out>)

    assert {:ok, program} = XSLT.compile(sheet(body))
    expected = ~s(<out xmlns:p="urn:p" xmlns:q="urn:q"/>)

    assert {:ok, ^expected} =
             XML.transform(source, program,
               max_output_bytes: byte_size(expected),
               max_attributes: 2
             )

    for opts <- [
          [max_output_bytes: byte_size(expected) - 1],
          [max_attributes: 1],
          [max_string_bytes: 4]
        ] do
      assert {:error, [%{code: :limit_exceeded}]} = XML.transform(source, program, opts)
    end
  end
end
