defmodule Formata.XML.C14NTest do
  use ExUnit.Case, async: true

  alias Formata.Error
  alias Formata.XML
  alias Formata.XML.{Attribute, C14N, Comment, Document, Element, Name, XPath}

  doctest C14N

  test "binary, document, element and iodata entry points agree" do
    xml = ~s(<e b="2" a="1"><![CDATA[a<&]]><!--x--><empty/></e>)
    expected = ~s(<e a="1" b="2">a&lt;&amp;<empty></empty></e>)
    assert {:ok, doc} = XML.decode(xml)

    for source <- [xml, doc, doc.root] do
      assert {:ok, ^expected} = XML.canonicalize(source)
      assert {:ok, data} = XML.canonicalize_to_iodata(source)
      assert IO.iodata_to_binary(data) == expected
    end

    assert {:ok, ^xml} = XML.encode(doc)
    assert {:ok, ^expected} = XML.canonicalize(expected)
  end

  test "no declaration, BOM or padding and no Unicode normalization" do
    source = "\uFEFF<?xml version='1.0'?>\r\n <r>\u00E9 e\u0301\r\n</r>\n"
    assert {:ok, "<r>\u00E9 e\u0301\n</r>"} = XML.canonicalize(source)
    assert {:ok, "<r></r>"} = XML.canonicalize("<!--a--><r/><!--b-->")
  end

  test "namespace URI values are escaped as attributes and do not rewrite prefixes" do
    xml = ~s(<x:r xmlns:x="urn:example?a=1&amp;b=2" x:x="&gt;&quot;"/>)
    expected = ~s(<x:r xmlns:x="urn:example?a=1&amp;b=2" x:x=">&quot;"></x:r>)

    for mode <- [:inclusive, :exclusive],
        do: assert({:ok, ^expected} = XML.canonicalize(xml, mode: mode))
  end

  test "selected subtree retains in-scope namespaces and nearest xml:* values" do
    source =
      ~s(<?p?><r xmlns="urn:r" xmlns:p="urn:p" xml:id="i" xml:lang="en" xml:base="a/">) <>
        ~s(<g xml:lang="zh" xml:base="b/" not-inherited="1" xmlns:q="urn:q">) <>
        ~s(<p:a xml:space="preserve" type="q:T"><b/></p:a></g></r><!--after-->)

    assert {:ok, doc} = XML.decode(source)
    opts = [namespaces: %{"a" => "urn:p"}]
    assert {:ok, query} = XPath.compile("//a:a", opts)

    expected =
      ~s(<p:a xmlns="urn:r" xmlns:p="urn:p" xmlns:q="urn:q" type="q:T" ) <>
        ~s(xml:base="b/" xml:id="i" xml:lang="zh" xml:space="preserve"><b></b></p:a>)

    assert {:ok, ^expected} = XML.canonicalize(doc, select: query, with_comments: true)
    assert {:ok, ^expected} = XML.canonicalize(source, select: "//a:a", xpath_options: opts)

    assert {:ok,
            ~s(<p:a xmlns:p="urn:p" type="q:T" xml:space="preserve"><b xmlns="urn:r"></b></p:a>)} =
             XML.canonicalize(doc, select: query, mode: :exclusive)

    assert {:ok,
            ~s(<p:a xmlns="urn:r" xmlns:p="urn:p" xmlns:q="urn:q" type="q:T" xml:space="preserve"><b></b></p:a>)} =
             XML.canonicalize(doc,
               select: query,
               mode: :exclusive,
               inclusive_prefixes: ["q", "#default"]
             )

    assert {:ok, [bare]} = XML.xpath(doc, query)
    assert {:error, [%Error{code: :unbound_prefix}]} = XML.canonicalize(bare)
  end

  test "equal subtrees inherit from their actual occurrence and local xml:* wins" do
    xml =
      ~s(<r xml:lang="en"><g xmlns:n="urn:1"><e/></g><g xmlns:n="urn:2" xml:lang="es"><e/></g></r>)

    assert {:ok, [a, b]} = XML.decode(xml) |> elem(1) |> XML.xpath("//e")
    assert a == b

    assert {:ok, ~s(<e xmlns:n="urn:2" xml:lang="es"></e>)} =
             XML.canonicalize(xml, select: "(//e)[2]")

    assert {:ok, ~s(<e xmlns:n="urn:1" xml:lang="en"></e>)} =
             XML.canonicalize(xml, select: "(//e)[1]")

    assert {:ok, ~s(<e xml:lang="fr"></e>)} =
             XML.canonicalize(~s(<r xml:lang="en"><e xml:lang="fr"/></r>), select: "//e")
  end

  test "namespace resets and overrides respect output ancestry" do
    xml = ~s(<r xmlns="urn:a" xmlns:p="urn:p"><p:b xmlns=""><x/></p:b></r>)

    assert {:ok, ~s(<r xmlns="urn:a"><p:b xmlns:p="urn:p"><x xmlns=""></x></p:b></r>)} =
             XML.canonicalize(xml, mode: :exclusive)

    assert {:ok, ~s(<r xmlns="urn:a"><p:b xmlns="" xmlns:p="urn:p"><x></x></p:b></r>)} =
             XML.canonicalize(xml, mode: :exclusive, inclusive_prefixes: ["#default"])

    assert {:ok, ~s(<p:b xmlns:p="urn:p"><x></x></p:b>)} =
             XML.canonicalize(xml, select: "/*/*")
  end

  test "selection must identify exactly one element" do
    doc = ~s(<r id="r"><e/><e/>text</r>)

    for expr <- ["/", "//e", "//absent", "//@id", "//text()", "count(//e)", "true()", "'x'"] do
      assert {:error, [%Error{code: :invalid_selection}]} = XML.canonicalize(doc, select: expr)
    end

    assert {:error, [%Error{kind: :parse}]} = XML.canonicalize(doc, select: "//[")

    assert {:error, [%Error{code: :limit_exceeded, details: %{limit: :max_operations}}]} =
             XML.canonicalize(doc, select: "/*", xpath_options: [max_operations: 1])
  end

  test "rejects relative namespace URIs anywhere without changing ordinary encoding" do
    source = ~s(<r><skip xmlns:p="../example"/><e/></r>)
    assert {:ok, doc} = XML.decode(source)
    assert {:ok, ^source} = XML.encode(doc)

    for opts <- [[], [select: "//e"], [mode: :exclusive], [mode: :exclusive, select: "//skip"]] do
      assert {:error, [%Error{code: :invalid_namespace, backend: C14N}]} =
               XML.canonicalize(doc, opts)
    end
  end

  test "validates omitted comments, malformed attributes and names before output" do
    root = %Element{name: %Name{local: "r"}}
    attr = %Attribute{name: %Name{local: "xmlns"}, value: 42}

    for tree <- [
          %{root | attributes: [attr]},
          %{root | namespaces: %{"p" => <<255>>}},
          %{root | name: %Name{local: "r", uri: "urn:r"}},
          %{root | children: [%Comment{value: "--"}]},
          %{root | children: ["ok", "adjacent"]},
          %Document{root: root, prolog: ["unexpected"]}
        ] do
      assert {:error, [%Error{kind: :encode, format: :xml}]} = XML.encode(tree)
      assert {:error, [%Error{kind: :encode, backend: C14N}]} = XML.canonicalize(tree)
    end

    assert {:error, [%Error{path: [:attributes, 1]}]} =
             XML.canonicalize(%{
               root
               | attributes: [
                   %{attr | name: %Name{local: "z"}, value: "v"},
                   %{attr | name: %Name{local: "a"}, value: <<0>>}
                 ]
             })

    assert {:error, [%Error{code: :invalid_root}]} = XML.canonicalize(%{})
    assert {:error, [%Error{format: :xml}]} = XML.canonicalize("<!DOCTYPE r><r/>")
    assert {:error, [%Error{kind: :parse}]} = XML.canonicalize("<r>")
  end

  test "strict option checking" do
    for opts <- [
          [mode: :other],
          [mode: :inclusive, mode: :exclusive],
          [with_comments: 1],
          [inclusive_prefixes: ["p"]],
          [mode: :exclusive, inclusive_prefixes: ["p:q"]],
          [mode: :exclusive, inclusive_prefixes: [nil]],
          [mode: :exclusive, inclusive_prefixes: ["xmlns"]],
          [select: true],
          [xpath_options: []],
          [max_bytes: 0],
          [unknown: 0],
          [:mode],
          %{}
        ] do
      assert {:error, [%Error{code: :invalid_option}]} = XML.canonicalize("<a/>", opts)
    end
  end

  test "byte limits count canonical output and independently bound binary input" do
    xml = ~s(<?xml version="1.0"?><!--ignored--><e xmlns:p="urn:unneeded"/><!--end-->)
    assert {:ok, doc} = XML.decode(xml)
    assert {:ok, "<e></e>"} = XML.canonicalize(doc, mode: :exclusive, max_bytes: 7)

    assert {:error, [%Error{kind: :parse, code: :limit_exceeded}]} =
             XML.canonicalize(xml, mode: :exclusive, max_bytes: 7)

    assert {:error, [%Error{kind: :encode, code: :limit_exceeded}]} =
             XML.canonicalize("<e/>", max_bytes: 6)

    assert {:error, [%Error{details: %{limit: :max_nodes}}]} =
             XML.canonicalize(doc, max_nodes: 2)
  end

  test "node, attribute and byte bounds include expanded tags, inherited fields and escapes" do
    xml = ~s(<r xmlns:p="urn:p" xml:lang="en"><p:a id="v"><b/>&amp;</p:a></r>)
    assert {:ok, doc} = XML.decode(xml)
    opts = [select: "/*/*", max_nodes: 3, max_depth: 1, max_attributes: 3]
    assert {:ok, bytes} = XML.canonicalize(doc, opts)
    assert {:ok, ^bytes} = XML.canonicalize(doc, [max_bytes: byte_size(bytes)] ++ opts)

    for {key, value} <- [
          max_bytes: byte_size(bytes) - 1,
          max_nodes: 2,
          max_depth: 0,
          max_attributes: 2
        ] do
      assert {:error, [%Error{code: :limit_exceeded, details: %{limit: ^key}}]} =
               XML.canonicalize(doc, Keyword.put(opts, key, value))
    end
  end

  test "CDATA escaping crosses chunk boundaries and remains idempotent" do
    payload = String.duplicate("a", 8191) <> "雪<&>" <> String.duplicate(">", 8192)
    xml = "<r><![CDATA[" <> payload <> "]]></r>"
    assert {:ok, bytes} = XML.canonicalize(xml)
    assert {:ok, ^bytes} = XML.canonicalize(bytes)
    assert {:ok, %Document{root: %Element{children: [^payload]}}} = XML.decode(bytes)

    assert {:error, [%Error{code: :limit_exceeded}]} =
             XML.canonicalize(xml, max_bytes: byte_size(xml))
  end
end
