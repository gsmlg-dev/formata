defmodule Formata.XML.XPath.ContextTest do
  use ExUnit.Case, async: true
  alias Formata.XML
  alias Formata.XML.XPath

  @xml """
  <?before input?><r xmlns:n="urn:outer">
    <a key="one"><n:v>1</n:v><n:v>2</n:v></a>
    <a key="two" xmlns:n="urn:inner"><n:v>3</n:v><n:v>4</n:v></a>
    <a key="three"><n:v>5</n:v><n:v>6</n:v></a>
  </r><!--after-->
  """

  setup do
    {:ok, doc} = XML.decode(@xml)
    {:ok, ctx} = XPath.prepare(doc, id_attributes: ["key"])
    %{doc: doc, ctx: ctx}
  end

  test "preserves node identity, prolog and ID table with different queries", %{
    doc: doc,
    ctx: ctx
  } do
    assert {:ok, [^doc]} = XML.xpath(ctx, ".")
    assert {:ok, ["3", "4"]} = XML.xpath(ctx, "id('two')/*/text()")
    assert {:ok, []} = XML.xpath(doc, "id('two')")
    assert {:ok, 3.0} = XML.xpath(ctx, "count(//a/namespace::n | id('one')/namespace::n)")
    assert {:ok, "urn:inner"} = XML.xpath(ctx, "string(id('two')/namespace::n)")

    for expr <- [
          "/node()",
          "//a[2]/preceding::node()",
          "//a/namespace::n/parent::a/@key",
          "id('one three')/*/text()",
          "count(//a | //a[2])",
          "//a/../a[position() = last()]"
        ] do
      assert {:ok, expected} = XML.xpath(doc, expr, id_attributes: ["key"])
      assert {:ok, ^expected} = XML.xpath(ctx, expr)
    end
  end

  test "variable selectors share occurrences and bindings do not leak across calls", %{ctx: ctx} do
    {:ok, set} = XPath.compile("//a")
    {:ok, expr} = XPath.compile("count($set[$i] | id('one'))")
    assert {:ok, 1.0} = XML.xpath(ctx, expr, variables: %{"set" => set, "i" => 1})
    assert {:ok, 2.0} = XML.xpath(ctx, expr, variables: %{"set" => set, "i" => 2})
    assert {:error, [%{code: :unbound_variable}]} = XML.xpath(ctx, expr)

    assert {:ok, ["1", "2", "5", "6"]} =
             XML.xpath(ctx, "//p:v/text()", namespaces: %{"p" => "urn:outer"})

    assert {:ok, ["3", "4"]} = XML.xpath(ctx, "//p:v/text()", namespaces: %{"p" => "urn:inner"})
  end

  test "namespace-free indexes support prefixed names but reject direct and indirect namespace axes",
       %{doc: doc} do
    {:ok, ctx} = XPath.prepare(doc, namespace_nodes: false)
    {:ok, ns} = XPath.compile("//a/namespace::n")
    assert {:ok, 2.0} = XML.xpath(ctx, "count(//p:v)", namespaces: %{"p" => "urn:inner"})
    assert {:error, [%{code: :namespace_axis_unavailable}]} = XML.xpath(ctx, ns)

    assert {:error, [%{code: :namespace_axis_unavailable}]} =
             XML.xpath(ctx, "$x", variables: %{"x" => ns})
  end

  test "preparation checks input and separates index, compile and evaluation options", %{
    doc: doc,
    ctx: ctx
  } do
    for bad <- [nil, "<r/>", ctx] do
      assert {:error, [%{code: :invalid_context}]} = XPath.prepare(bad)
    end

    for opts <- [
          [max_nodes: 0],
          [variables: %{}],
          [id_attributes: [nil]],
          [max_depth: 1],
          [namespace_nodes: "no"],
          [namespaces: %{}],
          [max_nodes: 1, max_nodes: 2],
          nil
        ] do
      assert {:error, [%{code: :invalid_option}]} = XPath.prepare(doc, opts)
    end

    improper = [id_attributes: ["key" | :invalid]]
    assert {:error, [%{code: :invalid_option}]} = XPath.prepare(doc, improper)
    assert {:error, [%{code: :invalid_option}]} = XML.xpath(doc, ".", improper)
    assert {:error, [%{code: :invalid_option}]} = XML.xpath(ctx, ".", id_attributes: [])
    assert {:error, [%{code: :invalid_option}]} = XML.xpath(ctx, ".", namespace_nodes: true)
    refute inspect(ctx) =~ "urn:inner"
  end

  test "each evaluation starts fresh and cannot bypass limits by reusing the index" do
    {:ok, doc} = XML.decode("<r>abc<![CDATA[d]]></r>")
    assert {:error, [%{details: %{limit: :max_nodes}}]} = XPath.prepare(doc, max_nodes: 3)
    assert {:ok, ctx} = XPath.prepare(doc, max_nodes: 4, max_operations: 8, max_string_bytes: 4)

    assert {:error, [%{details: %{limit: :max_string_bytes}}]} =
             XML.xpath(ctx, "1", max_string_bytes: 3)

    assert {:error, [%{details: %{limit: :max_nodes}}]} = XML.xpath(ctx, "1", max_nodes: 3)

    assert {:error, [%{details: %{limit: :max_operations}}]} =
             XML.xpath(ctx, "//node()", max_operations: 1)

    assert {:error, [%{details: %{limit: :max_operations, max: 8}}]} =
             XML.xpath(ctx, "1+1+1+1+1", max_operations: 1000)

    assert {:error, [%{details: %{limit: :max_string_bytes, max: 4}}]} =
             XML.xpath(ctx, "'12345'", max_string_bytes: 10)

    for _ <- 1..5, do: assert({:ok, "abcd"} = XML.xpath(ctx, "string()"))
  end

  test "standalone context has the original element and a synthetic document", %{doc: doc} do
    {:ok, [item]} = XML.xpath(doc, "//a[1]")
    {:ok, ctx} = XPath.prepare(item)
    assert {:ok, [^item]} = XML.xpath(ctx, ".")
    assert {:ok, [%XML.Document{root: ^item}]} = XML.xpath(ctx, "..")
    assert {:ok, ["1", "2"]} = XML.xpath(ctx, "/a/*/text()")
  end
end
