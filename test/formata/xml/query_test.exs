defmodule Formata.XML.QueryTest do
  use ExUnit.Case, async: true

  alias Formata.XML.Query

  test "child selection matches expanded names in order without searching grandchildren" do
    xml = """
    <list xmlns="urn:docs" xmlns:d="urn:docs" xmlns:o="urn:other">
      <item>first</item><d:item>second</d:item><o:item>other</o:item>
      <group><item>nested</item></group><item xmlns="">plain</item>
    </list>
    """

    assert {:ok, doc} = Formata.decode(xml, :xml)
    selector = {"urn:docs", "item"}
    assert [first, second] = Query.children(doc, selector)
    assert Query.text(first) == "first"
    assert Query.text(second) == "second"
    assert Query.child_text(doc.root, selector) == "first"
    assert Query.child_text(doc, {"urn:other", "item"}) == "other"
    assert Query.child_text(doc, "item") == "plain"
    assert Query.children(doc, "item") == Query.children(doc.root, {nil, "item"})
    assert Query.children(doc, "missing") == []
  end

  test "unprefixed attributes stay unqualified and empty values remain distinguishable" do
    xml = ~s(<r xmlns="u:doc" xmlns:x="u:doc" id="" x:id="42" xml:lang="en"/>)
    assert {:ok, doc} = Formata.decode(xml, :xml)

    assert Query.attribute(doc, "id") == ""
    assert Query.attribute(doc.root, {nil, "id"}) == ""
    assert Query.attribute(doc, {"u:doc", "id"}) == "42"
    assert Query.attribute(doc, {"http://www.w3.org/XML/1998/namespace", "lang"}) == "en"
    assert Query.attribute(doc, "xmlns") == nil
    assert Query.attribute(doc, "missing") == nil
  end

  test "an empty first child remains distinct from a missing child" do
    assert {:ok, doc} = Formata.decode("<r><v/><v>later</v></r>", :xml)
    assert Query.child_text(doc, "v") == ""
    assert Query.child_text(doc, "other") == nil
  end

  test "text preserves whitespace, mixed content and CDATA across descendant elements" do
    xml = "<r> A <b>B<!--hidden--><?skip me?><i>雪</i><![CDATA[<&]]></b> C&amp;D  </r>"
    assert {:ok, doc} = Formata.decode(xml, :xml)
    assert Query.text(doc) == " A B雪<& C&D  "
    assert Query.child_text(doc, "b") == "B雪<&"
    assert Query.child_text(doc, "i") == nil
  end
end
