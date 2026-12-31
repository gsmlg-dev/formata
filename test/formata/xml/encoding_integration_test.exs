defmodule Formata.XML.EncodingIntegrationTest do
  use ExUnit.Case, async: true

  alias Formata.{Schema, XML}
  alias Formata.Schema.XMLInference
  alias Formata.XML.XSLT

  @xs "http://www.w3.org/2001/XMLSchema"
  @xsl "http://www.w3.org/1999/XSL/Transform"

  defp utf16(body, order) do
    bom = if order == :little, do: <<255, 254>>, else: <<254, 255>>
    xml = ~s(<?xml version="1.0" encoding="UTF-16"?>) <> body
    bom <> :unicode.characters_to_binary(xml, :utf8, {:utf16, order})
  end

  defp latin1(body) do
    xml = ~s(<?xml version="1.0" encoding="ISO-8859-1"?>) <> body
    :unicode.characters_to_binary(xml, :utf8, :latin1)
  end

  defp ascii(body), do: ~s(<?xml version="1.0" encoding="US-ASCII"?>) <> body

  defp style(body),
    do: ~s(<xsl:stylesheet xmlns:xsl="#{@xsl}" version="1.0">#{body}</xsl:stylesheet>)

  test "the codec, XPath and canonicalization agree across encodings" do
    root = ~s(<p title="café">雪🦊</p>)

    for bytes <- [
          utf16(root, :little),
          utf16(root, :big),
          latin1(~s(<p title="café">&#38634;&#129418;</p>)),
          ascii(~s(<p title="caf&#233;">&#38634;&#129418;</p>))
        ] do
      assert {:ok, doc} = Formata.decode(bytes, :xml)
      assert doc.declaration.encoding == "UTF-8"
      assert {:ok, "雪🦊"} = XML.xpath(doc, "string(/p)")
      assert {:ok, ^root} = XML.canonicalize(bytes)
      assert {:ok, xml} = Formata.encode(doc, :xml)
      assert xml == ~s(<?xml version="1.0" encoding="UTF-8"?>) <> root
      assert {:ok, ^doc} = XML.decode(xml)
    end
  end

  test "XSD compilation counts the original bytes of the schema and its included document" do
    main =
      utf16(
        ~s(<xs:schema xmlns:xs="#{@xs}"><xs:include schemaLocation="types.xsd"/></xs:schema>),
        :big
      )

    types =
      latin1("""
      <xs:schema xmlns:xs="#{@xs}">
        <xs:element name="item" type="xs:string" fixed="café"/>
      </xs:schema>
      """)

    lookup = fn %{kind: :include, uri: "types.xsd"} -> {:ok, types} end
    size = byte_size(main) + byte_size(types)
    assert {:ok, schema} = Schema.xml_schema(main, resolver: lookup, max_bytes: size)

    assert {:error, [%{code: :limit_exceeded, details: %{limit: :max_bytes}}]} =
             Schema.xml_schema(main, resolver: lookup, max_bytes: size - 1)

    for input <- [
          utf16("<item>café</item>", :little),
          latin1("<item>café</item>"),
          ascii("<item>caf&#233;</item>")
        ] do
      assert :ok = Formata.validate(input, schema, max_bytes: byte_size(input))

      assert {:error, [%{code: :limit_exceeded, details: %{limit: :max_bytes}}]} =
               Formata.validate(input, schema, max_bytes: byte_size(input) - 1)
    end

    assert {:error, [%{kind: :validation}]} =
             Formata.validate(utf16("<item>🦊</item>", :big), schema)
  end

  test "inference accepts mixed samples with one cumulative input byte budget" do
    samples = [latin1("<café><n>3</n></café>"), utf16("<café><n>42</n></café>", :big)]
    size = Enum.sum(Enum.map(samples, &byte_size/1))
    assert {:ok, schema} = XMLInference.compile(samples, max_bytes: size)
    assert :ok = Formata.validate(utf16("<café><n>15</n></café>", :little), schema)

    assert {:error, [%{kind: :validation}]} =
             Formata.validate(latin1("<café><n>x</n></café>"), schema)

    assert {:error, [%{code: :limit_exceeded, details: %{limit: :max_bytes, sample: 1}}]} =
             XMLInference.compile(samples, max_bytes: size - 1)
  end

  test "XSLT modules and external documents detect encodings independently" do
    main = utf16(style(~s(<xsl:import href="dep.xsl"/><xsl:output method="text"/>)), :little)

    dep =
      latin1(
        style("""
        <xsl:template match="/">
          <xsl:text>café</xsl:text>
          <xsl:value-of select="r"/>
          <xsl:value-of select="document('a.xml')/a"/>
          <xsl:value-of select="document('b.xml')/b"/>
        </xsl:template>
        """)
      )

    resolver = fn %{kind: :import, uri: "dep.xsl"} -> {:ok, dep} end
    size = byte_size(main) + byte_size(dep)
    assert {:ok, sheet} = XSLT.compile(main, resolver: resolver, max_bytes: size)

    assert {:error, [%{code: :limit_exceeded}]} =
             XSLT.compile(main, resolver: resolver, max_bytes: size - 1)

    a = utf16("<a>雪</a>", :big)
    b = ascii("<b>&#233;</b>")
    source = utf16("<r>🦊</r>", :little)
    external = byte_size(a) + byte_size(b)

    fetch = fn
      %{kind: :document, uri: "a.xml"} -> {:ok, a}
      %{kind: :document, uri: "b.xml"} -> {:ok, b}
    end

    assert {:ok, "café🦊雪é"} =
             XML.transform(source, sheet, document_resolver: fetch, max_external_bytes: external)

    assert {:error,
            [%{code: :limit_exceeded, details: %{limit: :max_external_bytes, actual: ^external}}]} =
             XML.transform(source, sheet,
               document_resolver: fetch,
               max_external_bytes: external - 1
             )
  end

  test "XSLT XML output can feed the decoder without any caller-side transcoding" do
    for encoding <- ["UTF-16", "ISO-8859-1", "US-ASCII"] do
      stylesheet =
        style("""
        <xsl:output method="xml" encoding="#{encoding}"/>
        <xsl:template match="/"><r><xsl:value-of select="v"/></r></xsl:template>
        """)

      source = utf16("<v>é🦊</v>", :big)
      assert {:ok, bytes} = XML.transform(source, stylesheet)
      assert {:ok, tree} = XSLT.transform_to_document(source, stylesheet)
      assert {:ok, ^tree} = XML.decode(bytes)
    end
  end

  test "malformed encoded resources keep parser diagnostics across resolver boundaries" do
    prefix = utf16("<r>", :big)
    malformed = prefix <> <<0xD8, 0>>
    offset = byte_size(prefix)
    resolver = fn _ -> {:ok, malformed} end
    xsd = ~s(<xs:schema xmlns:xs="#{@xs}"><xs:include schemaLocation="bad"/></xs:schema>)

    assert {:error,
            [
              %{
                kind: :schema,
                code: :invalid_character,
                schema_path: [:documents, "bad"],
                location: %{offset: ^offset}
              }
            ]} =
             Schema.xml_schema(xsd, resolver: resolver)

    import_sheet = style(~s(<xsl:import href="bad"/>))

    assert {:error, [%{kind: :parse, code: :invalid_character, location: %{offset: ^offset}}]} =
             XSLT.compile(import_sheet, resolver: resolver)

    runtime_sheet =
      style(~s|<xsl:template match="/"><xsl:copy-of select="document('bad')"/></xsl:template>|)

    assert {:error, [%{kind: :parse, code: :invalid_character, location: %{offset: ^offset}}]} =
             XML.transform("<r/>", runtime_sheet, document_resolver: resolver)
  end

  test "encoded inputs preserve the DTD prohibition throughout the XML stack" do
    input = utf16("<!DOCTYPE r><r/>", :big)
    assert {:error, [%{code: :doctype}]} = XML.canonicalize(input)
    assert {:error, [%{code: :doctype}]} = Schema.xml_schema(input)
    assert {:error, [%{code: :doctype}]} = XMLInference.infer(input)
    assert {:error, [%{code: :doctype}]} = XSLT.compile(input)
  end
end
