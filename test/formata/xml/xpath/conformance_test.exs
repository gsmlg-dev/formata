defmodule Formata.XML.XPath.ConformanceTest do
  use ExUnit.Case, async: true

  alias Formata.XML
  alias Formata.XML.{Attribute, Comment, Element, Name, ProcessingInstruction}

  @ns %{"v" => "urn:meta"}
  @xml "<?index all?><r xmlns:q='urn:meta' xml:lang='en-US'>" <>
         "<g k='a'><i id='a'>1</i><i id='b'>2</i></g>" <>
         "<g k='b'><i id='c'>2</i><i id='d'>9</i><q:i q:id='e'>10</q:i></g>" <>
         "<p>a<![CDATA[b]]>c<em>d</em><!--m--><?go now?>f</p><s/><s/></r><!--after-->"

  setup do
    {:ok, doc} = XML.decode(@xml)
    %{doc: doc}
  end

  test "ListObjectsV2 queries bind the default namespace to an explicit prefix" do
    uri = "http://s3.amazonaws.com/doc/2006-03-01/"

    xml = """
    <ListBucketResult xmlns="#{uri}">
      <Contents><Key>empty</Key><Size>0</Size></Contents>
      <Contents><Key>雪/a&amp;b</Key><Size>42</Size></Contents>
    </ListBucketResult>
    """

    assert {:ok, doc} = XML.decode(xml)
    opts = [namespaces: %{"s" => uri}]
    assert {:ok, []} = XML.xpath(doc, "//Contents", opts)

    assert {:ok, ["雪/a&b"]} =
             XML.xpath(doc, "/s:ListBucketResult/s:Contents[s:Size > 0]/s:Key/text()", opts)

    assert {:ok, 42.0} = XML.xpath(doc, "sum(//s:Size)", opts)
  end

  test "a predicate uses axis order and the context of its own step", %{doc: doc} do
    assert values(doc, "//i[1]/@id") == ["a", "c"]
    assert values(doc, "(//i)[1]/@id") == ["a"]
    assert values(doc, "//g/i[. >= 2][1]/@id") == ["b", "c"]
    assert values(doc, "//i[@id='d']/preceding::i[1]/@id") == ["c"]
    assert values(doc, "(//i[@id='d']/preceding::i)[1]/@id") == ["a"]
    assert values(doc, "//i[@id='d']/ancestor::*[1]/@k") == ["b"]
    assert values(doc, "//i[@id='d']/preceding::i/@id") == ["a", "b", "c"]
  end

  test "node identity survives equal values, repeated traversal, and overlapping unions", %{
    doc: doc
  } do
    assert {:ok, [%Element{} = first, %Element{} = second]} = XML.xpath(doc, "//s | //s")
    assert first == second
    assert values(doc, "//i/.. | //g") == Enum.take(doc.root.children, 2)
    assert values(doc, "(//i | //i[2])/../@k") == ["a", "b"]
    assert values(doc, "//i/@id/../text()") == ["1", "2", "2", "9"]
    assert values(doc, "//i[2]/@id | //i[1]/@id") == ["a", "b", "c", "d"]
  end

  test "text coalesces across CDATA but stops at elements, comments, and instructions", %{
    doc: doc
  } do
    assert {:ok,
            [
              "abc",
              %Element{name: %Name{local: "em"}},
              %Comment{value: "m"},
              %ProcessingInstruction{target: "go", data: "now"},
              "f"
            ]} =
             XML.xpath(doc, "/r/p/node()")

    assert {:ok, "abcdf"} = XML.xpath(doc, "string(/r/p)")

    assert {:ok, [%ProcessingInstruction{target: "index"}, %Comment{value: "after"}]} =
             XML.xpath(doc, "/comment() | /processing-instruction('index')")

    assert {:ok, [%Attribute{name: %Name{local: "id", uri: "urn:meta", prefix: "q"}, value: "e"}]} =
             XML.xpath(doc, "//v:*/@v:id", namespaces: @ns)
  end

  test "equality and inequality use independent existential tests", %{doc: doc} do
    assert {:ok, true} = XML.xpath(doc, "//g[1]/i = //g[2]/i")
    assert {:ok, true} = XML.xpath(doc, "//g[1]/i != //g[2]/i")
    assert {:ok, false} = XML.xpath(doc, "//missing != 'x'")
    assert {:ok, true} = XML.xpath(doc, "//missing = false()")
    assert {:ok, false} = XML.xpath(doc, "//s = false()")
    assert {:ok, true} = XML.xpath(doc, "//missing < true()")
    assert {:ok, true} = XML.xpath(doc, "false() < //s")
    assert {:ok, true} = XML.xpath(doc, "2 < //g[2]/i")
    assert {:ok, false} = XML.xpath(doc, "//g[1]/i > //g[2]/i")
  end

  test "empty CDATA contributes no text node and does not split adjacent content" do
    assert {:ok, doc} = XML.decode("<r><![CDATA[]]><a/>x<![CDATA[]]>y<![CDATA[]]></r>")
    assert {:ok, [%Element{}, "xy"]} = XML.xpath(doc, "/r/node()")
    assert {:ok, ["xy"]} = XML.xpath(doc, "/r/text()")
  end

  # XPath 1.0 §§2.2, 5. Attributes precede children in document order
  # and have no siblings or descendants of their own.
  test "attribute axes distinguish the owner from its children", %{doc: doc} do
    assert values(doc, "/r/g[1]/@k/following::*[1]/@id") == ["a"]
    assert values(doc, "/r/g[1]/@k/following-sibling::node()") == []
    assert values(doc, "/r/g[1]/@k/descendant::node()") == []
    assert values(doc, "/r/g[2]/@k/preceding::*[1]/@id") == ["b"]
  end

  @python System.get_env("FORMATA_XPATH_REFERENCE_PYTHON") || System.find_executable("python3")
  unless @python &&
           match?(
             {_, 0},
             System.cmd(@python, ["-I", "-c", "from lxml import etree"], stderr_to_stdout: true)
           ) do
    @tag skip: "install test-only lxml for independent XPath checks"
  end

  @tag :python
  test "XPath 1.0 results agree with libxml2 via lxml", %{doc: doc} do
    # Compare scalar results and ordered sequences of attribute values or text.
    axes =
      for start <- ["/r/g[1]", "/r/g[2]/i[1]", "/r/p/em", "/r/p/text()[1]"],
          axis <- ~w(child self parent ancestor ancestor-or-self descendant descendant-or-self
                      preceding following preceding-sibling following-sibling),
          selector <- ["1", "last()"] do
        "string(#{start}/#{axis}::node()[#{selector}])"
      end

    expressions = [
      "//i[1]/@id",
      "(//i)[1]/@id",
      "//g/i[last()]/@id",
      "(//i)[position() mod 2 = 1]/@id",
      "//i[preceding-sibling::i[1] = 2]/@id",
      "//i[lang('eN')]/following-sibling::*[1]/@*",
      "//i[@id='d']/preceding::i[1]/@id",
      "(/r/g/@k | //i/text())[position() <= 2]",
      "//g/descendant-or-self::*/@id",
      "/r/p/text()",
      "/r/p/text()[1]/following::text()[1]",
      "//i/@id/parent::i/text()",
      "count(//s | //s)",
      "count(/r/p/node())",
      "name(//v:*)",
      "namespace-uri(//v:*/@v:id)",
      "local-name(//processing-instruction('go'))",
      "string(/)",
      "string(//comment()[1])",
      "//g[1]/i = //g[2]/i",
      "//g[1]/i != //g[2]/i",
      "//s = false()",
      "2 < //g[2]/i",
      "sum(//i) div count(//i)",
      "1 + 2 * 3 - 4 div 2",
      "round(-1.5)",
      "substring('a😀éb', 2, 3)",
      "normalize-space(' a  b ')",
      "translate('abc', 'abbc', 'xy')",
      "contains(concat(//g/@k, //v:i), 'a1')",
      "not(//missing) and boolean(//s)"
    ]

    script = ~S"""
    import json, sys
    from lxml import etree
    xml, ns, expressions = json.loads(sys.argv[1])
    tree = etree.fromstring(xml.encode()).getroottree()
    print(json.dumps([tree.xpath(expr, namespaces=ns) for expr in expressions], allow_nan=False))
    """

    expressions = axes ++ expressions
    input = JSON.encode!([@xml, @ns, expressions])
    {output, status} = System.cmd(@python, ["-I", "-c", script, input], stderr_to_stdout: true)
    assert status == 0, output
    expected = JSON.decode!(output)
    assert length(expected) == length(expressions)

    for {expr, reference} <- Enum.zip(expressions, expected) do
      actual = values(doc, expr)

      assert actual === reference,
             "#{expr}: expected #{inspect(reference)}, got #{inspect(actual)}"
    end
  end

  defp values(doc, expr) do
    assert {:ok, result} = XML.xpath(doc, expr, namespaces: @ns)

    if is_list(result) do
      Enum.map(result, fn
        %Attribute{value: value} -> value
        node -> node
      end)
    else
      result
    end
  end
end
