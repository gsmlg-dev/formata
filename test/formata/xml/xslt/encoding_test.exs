defmodule Formata.XML.XSLT.EncodingTest do
  use ExUnit.Case, async: true

  alias Formata.XML
  alias Formata.XML.XSLT

  defp style(body, out) do
    """
    <xsl:stylesheet xmlns:xsl="http://www.w3.org/1999/XSL/Transform" version="1.0">
      <xsl:output #{out}/>
      <xsl:template match="/">#{body}</xsl:template>
    </xsl:stylesheet>
    """
  end

  defp run(sheet, opts \\ []), do: XSLT.transform("<r/>", sheet, opts)

  test "single-byte encodings emit references only in permitted XML contexts" do
    sheet = style(~s(<r a="é&amp;雪">é&lt;雪</r>), ~s(encoding="iso-8859-1"))
    assert {:ok, bytes} = run(sheet)

    assert bytes ==
             ~s(<?xml version="1.0" encoding="ISO-8859-1"?><r a=") <>
               <<233>> <> ~s(&amp;&#38634;">) <> <<233>> <> "&lt;&#38634;</r>"

    for body <- ["<é/>", "<r><xsl:comment>雪</xsl:comment></r>", "<r>🦊</r>"] do
      out = if body == "<r>🦊</r>", do: ~s(method="text"), else: ""

      assert {:error, [%{code: :unrepresentable}]} =
               run(style(body, ~s(#{out} encoding="US-ASCII")))
    end
  end

  test "CDATA and adjacent representable runs preserve characters across buffer boundaries" do
    prefix = String.duplicate("a", 8191)

    sheet =
      style(
        "<r>#{prefix}]]&gt;☃🦊&amp;&#13;z</r>",
        ~s(encoding="ASCII" omit-xml-declaration="yes" cdata-section-elements="r")
      )

    assert {:ok, text} = run(sheet)
    assert text =~ "]]>&#9731;"
    assert text =~ "&#129418;<![CDATA[&"
    assert {:ok, doc} = XML.decode(text)
    assert XML.text(doc) == prefix <> "]]>☃🦊&\rz"
    assert {:ok, ^text} = run(sheet, max_output_bytes: byte_size(text))

    assert {:error, [%{code: :limit_exceeded}]} =
             run(sheet, max_output_bytes: byte_size(text) - 1)
  end

  test "UTF-16 emits a BOM and surrogate pairs, and the document stays UTF-8" do
    sheet = style("<r>雪🦊</r>", ~s(encoding="utf-16"))
    assert {:ok, <<255, 254, data::binary>> = bytes} = run(sheet)

    assert :unicode.characters_to_binary(data, {:utf16, :little}) ==
             ~s(<?xml version="1.0" encoding="UTF-16"?><r>雪🦊</r>)

    assert {:ok, ^bytes} = run(sheet, max_output_bytes: byte_size(bytes))

    assert {:error, [%{code: :limit_exceeded}]} =
             run(sheet, max_output_bytes: byte_size(bytes) - 1)

    assert {:ok, doc} = XSLT.transform_to_document("<r/>", sheet)
    assert doc.declaration.encoding == "UTF-8"
    assert XML.text(doc) == "雪🦊"
  end

  test "byte allowances use serialized length, including empty output and compact Latin-1" do
    utf16 = ~s(method="text" encoding="UTF-16")
    assert {:ok, <<255, 254>>} = run(style("", utf16), max_output_bytes: 2)
    assert {:error, [%{code: :limit_exceeded}]} = run(style("", utf16), max_output_bytes: 1)
    assert {:ok, <<255, 254, 234, 150>>} = run(style("雪", utf16), max_output_bytes: 4)
    latin = style("éÜ", ~s(method="text" encoding="ISO-8859-1"))
    assert {:ok, <<233, 220>>} = run(latin, max_output_bytes: 2)
    assert {:error, [%{code: :limit_exceeded}]} = run(latin, max_output_bytes: 1)

    assert {:error, [%{code: :unrepresentable}]} =
             run(style("雪", ~s(method="text" encoding="ISO-8859-1")))
  end

  test "unknown encodings are rejected or explicitly replaced with UTF-8" do
    sheet = style("<r>é</r>", ~s(encoding="example-encoding"))
    assert {:error, [%{code: :unsupported_feature}]} = XSLT.compile(sheet)

    assert {:ok, ~s(<?xml version="1.0" encoding="UTF-8"?><r>é</r>)} =
             run(sheet, compatibility: :xalan)
  end
end
