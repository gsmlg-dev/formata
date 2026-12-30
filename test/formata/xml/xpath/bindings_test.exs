defmodule Formata.XML.XPath.BindingsTest do
  use ExUnit.Case, async: true

  alias Formata.XML
  alias Formata.XML.{Attribute, Element, XPath}
  alias Formata.XML.XPath.Namespace

  setup do
    {:ok, doc} =
      XML.decode("""
      <r xmlns:p="urn:outer" xmlns:t="urn:attrs" xml:lang="en">
        <a xml:id="ab" id="legacy" t:key="k">1</a>
        <a xml:id="bb" xmlns:p="urn:inner">2</a>
        <a xml:id="cc">3</a>
      </r>
      """)

    %{doc: doc}
  end

  test "variables retain types and names are expanded at compile time", %{doc: doc} do
    {:ok, q} = XPath.compile("//a[. > $v:min and $flag]/text()", namespaces: %{"v" => "urn:p"})
    vars = %{{"urn:p", "min"} => 1, "flag" => true}
    assert {:ok, ["2", "3"]} = XML.xpath(doc, q, variables: vars)
    assert {:ok, []} = XML.xpath(doc, q, variables: %{vars | "flag" => false})

    assert {:error, [%{code: :unbound_variable, details: %{name: {"urn:p", "min"}}}]} =
             XML.xpath(doc, q)

    assert {:ok, true} = XML.xpath(doc, "true() or $missing")
    assert {:ok, "a'b"} = XML.xpath(doc, "$x", variables: %{"x" => "a'b"})
    assert {:ok, 1.0} = XML.xpath(doc, "$x", variables: %{{nil, "x"} => 1})
    assert {:ok, :negative_infinity} = XML.xpath(doc, "$x div 0", variables: %{"x" => -2})
    assert {:ok, false} = XML.xpath(doc, "boolean($x)", variables: %{"x" => :nan})
  end

  test "compiled variable selectors use the same occurrence index", %{doc: doc} do
    {:ok, rows} = XPath.compile("/r/a[position() < 3]")
    {:ok, ns} = XPath.compile("//a/namespace::p")
    opts = [variables: %{"rows" => rows, "ns" => ns, "i" => 2}]
    assert {:ok, ["2"]} = XML.xpath(doc, "$rows[$i]/text()", opts)
    assert {:ok, 3.0} = XML.xpath(doc, "count($rows | $ns/parent::*)", opts)
    assert {:ok, 2.0} = XML.xpath(doc, "count($ns[. = 'urn:outer'])", opts)
    assert {:ok, 3.0} = XML.xpath(doc, "sum($rows)", opts)
    assert {:ok, other} = XML.decode("<r><a>42</a></r>")
    assert {:ok, 42.0} = XML.xpath(other, "sum($rows)", opts)

    assert {:error, [%{code: :limit_exceeded}]} =
             XML.xpath(doc, "$rows", [max_operations: 8] ++ opts)

    assert {:ok, bytes} = XML.canonicalize(doc, select: "$rows[$i]", xpath_options: opts)
    assert bytes =~ ~s(xml:id="bb")
  end

  test "variables cannot smuggle internal IDs, malformed strings or duplicate bindings", %{
    doc: doc
  } do
    for invalid <- [
          %{"x" => [0]},
          %{"x" => {:query, 1}},
          %{"x" => <<255>>},
          %{"x" => "a", {nil, "x"} => "b"},
          %{"x:y" => 1},
          %{"x" => nil},
          [],
          true
        ] do
      assert {:error, [%{code: :invalid_option}]} = XML.xpath(doc, "$x", variables: invalid)
    end

    assert {:error, [%{code: :limit_exceeded}]} =
             XML.xpath(doc, "$x", variables: %{"x" => "abc"}, max_string_bytes: 2)
  end

  test "namespace nodes precede attributes and never appear as children or siblings", %{doc: doc} do
    assert {:ok, [%Namespace{prefix: "p", uri: "urn:outer"}, %Attribute{value: "legacy"}]} =
             XML.xpath(doc, "id('ab')/@id | id('ab')/namespace::p")

    assert {:ok, [%Namespace{prefix: "p", uri: "urn:inner"}]} =
             XML.xpath(doc, "id('bb')/namespace::p[lang('en')]")

    assert {:ok, +0.0} =
             XML.xpath(
               doc,
               "count(//a/namespace::p/child::node() | //a/namespace::p/attribute::node())"
             )

    assert {:ok, ["2"]} = XML.xpath(doc, "id('bb')/namespace::p/following::text()[1]")

    assert {:ok, ["1"]} =
             XML.xpath(doc, "id('bb')/namespace::p/preceding::text()[normalize-space()][1]")

    assert {:ok, 3.0} = XML.xpath(doc, "count(//a[namespace::p]/descendant::node())")
    assert {:ok, 3.0} = XML.xpath(doc, "count(//a[namespace::p]/@xml:id)")
    assert {:ok, []} = XML.xpath(doc, "//a/namespace::p/preceding-sibling::node()")
    assert {:ok, []} = XML.xpath(doc, "//a/namespace::p/namespace::*")
    assert {:ok, []} = XML.xpath(doc, "//a/namespace::p:*", namespaces: %{"p" => "urn:outer"})
  end

  test "node limits include inherited namespace occurrences only when needed" do
    {:ok, doc} = XML.decode(~s(<r xmlns:p="u"><a/><a/></r>))
    assert {:ok, 3.0} = XML.xpath(doc, "count(//*)", max_nodes: 4)
    assert {:ok, 6.0} = XML.xpath(doc, "count(//namespace::*)", max_nodes: 10)

    assert {:error, [%{code: :limit_exceeded, details: %{limit: :max_nodes}}]} =
             XML.xpath(doc, "//namespace::*", max_nodes: 9)

    assert {:error, [%{code: :invalid_context}]} =
             XML.xpath(%{doc.root | namespaces: %{"p" => <<255>>}}, "namespace::*")
  end

  test "id uses XML whitespace and typed names, ignores ordinary id by default", %{doc: doc} do
    assert {:ok, []} = XML.xpath(doc, "id('legacy')")
    assert {:ok, ["1"]} = XML.xpath(doc, "id('legacy')/text()", id_attributes: ["id"])

    assert {:ok, ["1", "2"]} =
             XML.xpath(doc, "id('bb k k')/text()", id_attributes: [{"urn:attrs", "key"}])

    assert {:ok, []} = XML.xpath(doc, "id('bb cc')")
    assert {:ok, ["1", "2", "3"]} = XML.xpath(doc, "id(//@xml:id)/text()")
    assert {:error, [%{code: :invalid_option}]} = XML.xpath(doc, ".", id_attributes: [:id])

    assert {:error, [%{code: :limit_exceeded}]} =
             XML.xpath(doc, "id('" <> String.duplicate("ab ", 50) <> "')", max_operations: 20)
  end

  test "id returns the first occurrence of a duplicate and skips malformed names" do
    {:ok, tree} = XML.decode("<r><a xml:id='  z  '/><b xml:id='z'/><c xml:id='1'/></r>")
    assert {:ok, [%Element{name: %{local: "a"}}]} = XML.xpath(tree, "id('z 1')")

    assert {:ok, ["x"]} =
             XML.xpath(elem(XML.decode("<r xml:id='r'>x</r>"), 1).root, "id('r')/text()")
  end
end
