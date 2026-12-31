defmodule Formata.XML.XPath.AxisIndexTest do
  use ExUnit.Case, async: true

  alias Formata.XML
  alias Formata.XML.XPath.{Budget, Index, Namespace}

  test "a detached subtree recovers the prefixes of the root and its own attributes" do
    {:ok, doc} =
      XML.decode("""
      <outer xmlns:p="urn:p" xmlns:a="urn:a" xmlns:unused="urn:unused">
        <p:root a:n="1" a:m="2"><child/></p:root>
      </outer>
      """)

    {:ok, [root]} = XML.xpath(doc, "/*/*")
    assert root.namespaces == %{}

    assert {:ok,
            [
              %Namespace{prefix: "a", uri: "urn:a"},
              %Namespace{prefix: "p", uri: "urn:p"},
              %Namespace{prefix: "xml"}
            ]} =
             XML.xpath(root, "namespace::*")

    assert {:ok, [^root]} = XML.xpath(root, "namespace::p/parent::*")
    assert {:ok, 2.0} = XML.xpath(root, "count(namespace::a | child/namespace::a)", max_nodes: 11)

    assert {:error, [%{code: :limit_exceeded, details: %{limit: :max_nodes}}]} =
             XML.xpath(root, "namespace::*", max_nodes: 10)

    assert {:error, [%{code: :invalid_context}]} =
             XML.xpath(%{root | namespaces: %{"p" => "urn:conflict"}}, "namespace::p")
  end

  test "default namespace reset and prefix rebinding are scoped to their own branches" do
    {:ok, doc} =
      XML.decode(
        ~s(<top xmlns="urn:d" xmlns:p="urn:p"><r p:k="1"><a/><b xmlns="" xmlns:p="urn:q"><x/></b><c/></r></top>)
      )

    [root] = doc.root.children
    assert {:ok, "urn:d"} = XML.xpath(root, "string(namespace::*[1])")
    assert {:ok, 3.0} = XML.xpath(root, "count(descendant-or-self::*/namespace::*[name()=''])")
    assert {:ok, 3.0} = XML.xpath(root, "count(descendant-or-self::*/namespace::p[.='urn:p'])")
    assert {:ok, 2.0} = XML.xpath(root, "count(descendant-or-self::*/namespace::p[.='urn:q'])")
    assert {:ok, "c"} = XML.xpath(root, "local-name(*[last()]/namespace::p/parent::*)")
  end

  test "following and preceding skip metadata even from the middle of an owner's bindings" do
    {:ok, doc} =
      XML.decode(
        ~s(<r xmlns:z="urn:z" xmlns:p="urn:p"><a k="1">first</a><b x="2" y="3"><c/>last</b></r>)
      )

    for from <- ["/r/b/namespace::p", "/r/b/@x"] do
      assert {:ok, "first"} = XML.xpath(doc, "string(#{from}/preceding::node()[1])")
      assert {:ok, "c"} = XML.xpath(doc, "name(#{from}/following::node()[1])")
      assert {:ok, 2.0} = XML.xpath(doc, "count(#{from}/following::node())")
      assert {:ok, 2.0} = XML.xpath(doc, "count(#{from}/preceding::node())")
      assert {:ok, []} = XML.xpath(doc, "#{from}/following-sibling::node()")
    end

    assert {:ok, "firstlast"} = XML.xpath(doc, "string(/r[namespace::z])")
  end

  test "skips preserve operation accounting and preparation records merged text size" do
    {:ok, doc} = XML.decode(~s(<r xmlns:z="urn:z"><a/><b x="1" y="2">雪<![CDATA[ok]]></b></r>))

    budget =
      Budget.new(%{max_nodes: 100, max_string_bytes: 10, max_text_size: 0, max_operations: 100})

    {index, 0, spent} = Index.build(doc, budget)
    assert spent.max_text_size == 5
    assert spent.scope == XML.Namespaces.initial()
    count = tuple_size(index)
    {forward, after_forward} = Index.select(index, 0, :descendant, :node, budget)
    {reverse, after_reverse} = Index.select(index, count - 1, :preceding, :node, budget)
    assert length(forward) == 4
    assert length(reverse) == 1
    assert after_forward.used == count
    assert after_reverse.used == count
  end
end
