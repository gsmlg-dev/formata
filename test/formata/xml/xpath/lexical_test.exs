defmodule Formata.XML.XPath.LexicalTest do
  use ExUnit.Case, async: true
  alias Formata.XML
  alias Formata.XML.{XPath, XSLT}

  test "a compiled query does not retain a large buffer behind its source" do
    value = String.duplicate("a", 100)
    padding = String.duplicate(" ", 1_000_000)

    for source <- ["'" <> value <> "'", "//" <> value, "$" <> value] do
      slice = binary_part(source <> padding, 0, byte_size(source))
      assert {:ok, query} = XPath.compile(slice)

      retained =
        case query.expression do
          {:path, :root, [_, {:child, {:name, nil, name}, []}]} -> name
          {:var, {nil, name}} -> name
          literal -> literal
        end

      assert retained == value
      assert :binary.referenced_byte_size(retained) <= 2 * byte_size(source)
    end

    uri = "urn:" <> value
    binding = binary_part(uri <> padding, 0, byte_size(uri))
    assert {:ok, query} = XPath.compile("p:*", namespaces: %{"p" => binding})
    assert {:path, :context, [{:child, {:name, retained, :any}, []}]} = query.expression
    assert retained == uri
    assert :binary.referenced_byte_size(retained) <= 2 * byte_size(uri)
  end

  test "the character after a QName colon gets the same diagnostic as the first character" do
    for head <- ["//", "@", "$", "child::", "namespace::"],
        prefix <- ["", "前:"],
        invalid <- [<<255>>, <<0>>, <<0xC2>>, "\uFFFF"] do
      start = "\r\n" <> head <> prefix

      assert {:error, [%{code: :invalid_character, location: location}]} =
               XPath.compile(start <> invalid)

      assert location == %{
               line: 2,
               column: String.length(head <> prefix) + 1,
               offset: byte_size(start)
             }
    end

    for suffix <- ["", " ", "9", "-", ".", " *"] do
      assert {:error, [%{code: :syntax, location: %{offset: 4}}]} =
               XPath.compile("//p:" <> suffix)
    end
  end

  test "QName operators, wildcards and function names preserve their lexical context" do
    xml = ~s(<r xmlns:q="urn:p"><q:div>4</q:div><q:mod>3</q:mod></r>)
    assert {:ok, doc} = XML.decode(xml)
    opts = [namespaces: %{"or" => "urn:p"}]
    assert {:ok, 8.0} = XML.xpath(doc, "/r/or:**2", opts)
    assert {:ok, 1.0} = XML.xpath(doc, "/r/or:div mod /r/or:mod", opts)
    assert {:ok, true} = XML.xpath(doc, "false()or/r/or:div", opts)

    assert {:ok, query} = XPath.compile("child :: r / or:* [1] / text()", opts)
    assert [{:ok, "4"}] = Enum.to_list(XML.Stream.xpath([xml], query))

    for source <- ["or:text ()", "or:node()", "or:comment()", "or:processing-instruction()"] do
      assert {:error, [%{code: :unsupported_function}]} = XPath.compile(source, opts)
    end
  end

  test "prefixed node-type spellings denote extension calls only in the XSLT dialect" do
    style = """
    <xsl:stylesheet xmlns:xsl="http://www.w3.org/1999/XSL/Transform" version="1.0" xmlns:p="urn:p">
      <xsl:output method="text"/>
      <xsl:template match="/">
        <xsl:value-of select="function-available('p:text') and p:text ()"/>
      </xsl:template>
    </xsl:stylesheet>
    """

    assert {:ok, "false"} = XSLT.transform("<doc/>", style)
  end
end
