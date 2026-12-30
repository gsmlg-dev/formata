defmodule Formata.XML.XPathTest do
  use ExUnit.Case, async: true

  alias Formata.Error
  alias Formata.XML
  alias Formata.XML.{Attribute, CDATA, Document, Element, Name, XPath}

  doctest XPath

  setup do
    {:ok, doc} = XML.decode(~s(<r xml:lang="en-US"><a id="1">01</a><a id="2">02</a></r>))
    %{doc: doc}
  end

  test "documents and standalone elements have different initial contexts", %{doc: doc} do
    root = doc.root
    assert {:ok, [^doc]} = XML.xpath(doc, ".")
    assert {:ok, [^root]} = XML.xpath(doc, "r")
    assert {:ok, [^root]} = XML.xpath(root, ".")
    assert {:ok, [^root]} = XML.xpath(root, "/r")
    assert {:ok, []} = XML.xpath(doc, "a")
    assert {:ok, ["01", "02"]} = XML.xpath(root, "./a/text()")
    assert {:ok, [%Document{root: ^root}]} = XML.xpath(root, "..")
    assert {:ok, []} = XML.xpath(root, "../..")
    assert {:ok, 1.0} = XML.xpath(root, "last()")
    assert {:ok, "0102"} = XML.xpath(doc, "string()")
    assert {:ok, "01"} = XML.xpath(doc, "string(//a)")
    assert {:ok, []} = XML.xpath(doc, "//a/@id/self::*")
    assert {:ok, [%Attribute{value: "2"}]} = XML.xpath(doc, "/r/a[last()]/@id/self::node()")
  end

  test "compiled expressions bind namespaces once and hold no per-tree state" do
    assert {:ok, query} =
             XPath.compile("//p:条目[@xml:lang='zh']/text()", namespaces: %{"p" => "urn:feed"})

    for {prefix, value} <- [{"s", "甲"}, {"p", "乙"}, {"alt", "丙"}] do
      xml = "<#{prefix}:条目 xmlns:#{prefix}='urn:feed' xml:lang='zh'>#{value}</#{prefix}:条目>"
      assert {:ok, doc} = XML.decode(xml)
      assert {:ok, [^value]} = XPath.evaluate(doc, query)
      assert {:ok, [^value]} = XML.xpath(doc, query, max_nodes: 4)
      assert {:ok, []} = XML.xpath(doc, "//条目")
      assert {:error, [%Error{code: :unbound_prefix}]} = XML.xpath(doc, "//#{prefix}:条目")
      assert {:error, [%Error{code: :invalid_option}]} = XML.xpath(doc, query, namespaces: %{})
    end
  end

  test "language scope, name functions, and general function arguments", %{doc: doc} do
    assert {:ok, true} = XML.xpath(doc, "boolean(//a/@id[lang('eN')])")
    assert {:ok, "xml:lang"} = XML.xpath(doc, "name(//@xml:lang)")
    assert {:ok, "lang"} = XML.xpath(doc, "local-name(//@xml:lang)")

    assert {:ok, "http://www.w3.org/XML/1998/namespace"} =
             XML.xpath(doc, "namespace-uri(//@xml:lang)")

    assert {:ok, ""} = XML.xpath(doc, "name(//unknown)")
    assert {:ok, ""} = XML.xpath(doc, "namespace-uri(//a)")
    assert {:ok, "1:01"} = XML.xpath(doc, "concat(//a/@id, ':', //a)")
    assert {:ok, "0102"} = XML.xpath(doc, "normalize-space()")
    assert {:ok, 3.0} = XML.xpath(doc, "sum(/r/a)")
    assert {:ok, +0.0} = XML.xpath(doc, "sum(/empty)")

    assert {:ok, changed} =
             XML.decode("<r xml:lang='zh-CN'><a xml:lang=''/><a xml:lang='en'/><a/></r>")

    assert {:ok, 1.0} = XML.xpath(changed, "count(//a[lang('zh')])")
    assert {:ok, 1.0} = XML.xpath(changed, "count(//a[lang('en')])")
  end

  test "scalar coercions, non-finite predicates, and logical short circuit", %{doc: doc} do
    assert {:ok, []} = XML.xpath(doc, "//a[0 div 0] | //a[1 div 0] | //a[-1 div 0]")
    assert {:ok, :nan} = XML.xpath(doc, "number(//missing)")
    assert {:ok, :negative_infinity} = XML.xpath(doc, "1 div -0")
    assert {:ok, true} = XML.xpath(doc, "true() or count(1)")
    assert {:ok, false} = XML.xpath(doc, "false() and (0 | //a)")
    assert {:ok, true} = XML.xpath(doc, "1 = //a and //a != 1 and //a != '1'")
    assert {:ok, true} = XML.xpath(doc, "2 = //a and '02' = //a")
    assert {:ok, false} = XML.xpath(doc, "not(//a) or //a = '1'")
    assert {:ok, ["02"]} = XML.xpath(doc, "//a[last() - 1 + 1][position()=1]/text()")
    assert {:ok, tree} = XML.decode("<r><x>nan</x><x>5</x><y>2</y><y>5</y></r>")

    for {op, expected} <- [
          {"<", false},
          {"<=", true},
          {">", true},
          {">=", true},
          {"=", true},
          {"!=", true}
        ] do
      assert {:ok, ^expected} = XML.xpath(tree, "//x " <> op <> " //y")
    end
  end

  test "invalid node-set operands are errors, including empty group filters", %{doc: doc} do
    for expr <- [
          "'x'/foo",
          "('')[1]",
          "1 | /",
          "true() | true()",
          "count(2)",
          "sum('a')",
          "name(false())"
        ] do
      assert {:error, [%Error{kind: :transform, code: :invalid_type, format: :xml}]} =
               XML.xpath(doc, expr)
    end
  end

  test "invalid bindings and options produce structured failures", %{doc: doc} do
    for invalid <- [
          %{nil => "urn:test"},
          %{"xml" => "urn:test"},
          %{"xmlns" => "urn:test"},
          %{"bad:name" => "urn:test"},
          %{"p" => ""},
          %{"p" => <<255>>},
          %{"x" => "urn:bad uri"},
          %{"p" => :value},
          [p: "urn:p"]
        ] do
      assert {:error, [%Error{kind: :unsupported, code: :invalid_option}]} =
               XPath.compile("//p:item", namespaces: invalid)
    end

    for opts <- [
          [:bad],
          [max_depth: -1],
          [max_bytes: 0],
          [max_string_bytes: nil],
          [max_operations: 0],
          [max_nodes: 1.5],
          [max_nodes: 3, max_nodes: 2],
          [unknown: 0]
        ] do
      assert {:error, [%Error{code: :invalid_option}]} = XML.xpath(doc, ".", opts)
    end

    assert {:error, [%Error{code: :unsupported_axis}]} = XPath.compile("invalid::*")
    assert {:error, [%Error{code: :unsupported_function}]} = XPath.compile("document('a')")
    assert {:error, [%Error{code: :unbound_prefix}]} = XPath.compile("$missing:x")
    assert {:error, [%Error{code: :invalid_character}]} = XPath.compile(<<255>>)

    assert {:error, [%Error{code: :syntax, location: %{line: 2, column: 4, offset: 9}}]} =
             XPath.compile("/雪\r\n / [")
  end

  test "limits govern compilation, the index, nested predicates, and scalar results", %{doc: doc} do
    assert {:ok, _} = XPath.compile("雪", max_bytes: 3, max_depth: 0)
    assert {:ok, _} = XML.xpath(doc, "/r/a", max_nodes: 9)
    assert {:ok, 1.0} = XML.xpath(doc, "1", max_operations: 3)

    for {expr, option, limit} <- [
          {"雪", :max_bytes, 2},
          {"//a[not(@id)]", :max_depth, 1},
          {"/r/a", :max_nodes, 8},
          {"//a[//a[@id=2]]", :max_operations, 24},
          {"string(/r)", :max_string_bytes, 3},
          {"concat('ab','ab')", :max_string_bytes, 3},
          {"'abcdef'", :max_string_bytes, 5}
        ] do
      assert {:error, [%Error{code: :limit_exceeded, details: %{limit: ^option, max: ^limit}}]} =
               XML.xpath(doc, expr, [{option, limit}])
    end

    assert {:ok, "0102"} = XML.xpath(doc, "string(/r)", max_string_bytes: 4)
  end

  test "invalid contexts fail and do not leave state behind", %{doc: doc} do
    for invalid <- [
          nil,
          "<r/>",
          %Document{root: nil},
          %Element{name: "r"},
          %{doc.root | children: [%CDATA{value: 1}]},
          %{doc.root | children: ["ok", <<255>>]},
          %{doc.root | attributes: [false]},
          %{doc.root | name: %Name{local: ""}}
        ] do
      assert {:error, [%Error{code: :invalid_context}]} = XML.xpath(invalid, ".")
    end

    bad = %{doc.root | name: %Name{local: "x", uri: <<255>>}}
    assert {:error, [%Error{code: :invalid_context}]} = XML.xpath(bad, "namespace-uri()")
    assert {:ok, ["01"]} = XML.xpath(doc, "/r/a[1]/text()")
  end
end
