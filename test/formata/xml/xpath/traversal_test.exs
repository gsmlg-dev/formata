defmodule Formata.XML.XPath.TraversalTest do
  use ExUnit.Case, async: true
  alias Formata.XML

  setup do
    {:ok, doc} =
      XML.decode("<r><g><i>1</i><g><i>2</i><i>3</i></g><i>4</i></g><g><i>5</i><i>6</i></g></r>")

    {:ok, ctx} = XML.XPath.prepare(doc)
    %{ctx: ctx}
  end

  test "nested descendant ranges merge without dropping a parent or counting it twice", %{
    ctx: ctx
  } do
    for path <- ["//g//i", "//g/descendant::i", "(//i | //g)//i", "//*//i", "//g//i | //i[1]"] do
      assert {:ok, ~w(1 2 3 4 5 6)} == XML.xpath(ctx, "(#{path})/text()")
    end

    assert {:ok, ~w(1 2 5)} == XML.xpath(ctx, "//g//i[1]/text()")
    assert {:ok, ~w(3 4 6)} == XML.xpath(ctx, "//g//i[last()]/text()")
    assert {:ok, ~w(1 2 5)} == XML.xpath(ctx, "//g/descendant::i[1]/text()")
    assert {:ok, ["1"]} = XML.xpath(ctx, "(//g//i)[1]/text()")
    assert {:ok, []} = XML.xpath(ctx, "//i[1.5]")
    assert {:ok, []} = XML.xpath(ctx, "//i[0]")
  end

  test "reverse and parenthesized axes choose different first matches", %{ctx: ctx} do
    assert {:ok, ["3"]} = XML.xpath(ctx, "//i[.='4']/preceding::i[1]/text()")
    assert {:ok, ["1"]} = XML.xpath(ctx, "(//i[.='4']/preceding::i)[1]/text()")
    assert {:ok, ["1"]} = XML.xpath(ctx, "//i[.='4']/preceding-sibling::i[1][last()]/text()")
    assert {:ok, ["1", "2", "3"]} = XML.xpath(ctx, "//i[.='4']/preceding::i/text()")
    assert {:ok, ["2"]} = XML.xpath(ctx, "//i[.='4']/preceding::i[.!='3'][1]/text()")
    assert {:ok, 6.0} = XML.xpath(ctx, "count(//i/descendant-or-self::i[1])")
    assert {:ok, ["2", "3"]} = XML.xpath(ctx, "//i[.='2']/ancestor::g[1]/i/text()")
  end

  test "first matching sibling stops the scan while ordinary predicates still observe every candidate" do
    {:ok, doc} = XML.decode("<r>" <> String.duplicate("<i/><other/>", 1500) <> "</r>")
    {:ok, ctx} = XML.XPath.prepare(doc, namespace_nodes: false)

    for axis <- ["preceding-sibling", "following-sibling"] do
      assert {:ok, 1499.0} = XML.xpath(ctx, "count(/r/i/#{axis}::i[1])", max_operations: 20_000)

      assert {:error, [%{details: %{limit: :max_operations}}]} =
               XML.xpath(ctx, "count(/r/i/#{axis}::i[last()])", max_operations: 20_000)
    end
  end

  test "unions merge by occurrence and comparison stays existential with non-numeric values" do
    {:ok, doc} = XML.decode("<r><a>x</a><a>2</a><a>2</a><b>2</b><b>3</b></r>")
    {:ok, ctx} = XML.XPath.prepare(doc)

    for source <- [doc, ctx] do
      assert {:ok, 3.0} = XML.xpath(source, "count(//a[2] | //a | //a[last()])")
      assert {:ok, true} = XML.xpath(source, "//a = //b and //a != //b")
      assert {:ok, true} = XML.xpath(source, "//a != //b[1]")
      assert {:ok, true} = XML.xpath(source, "//a < //b")
      assert {:ok, false} = XML.xpath(source, "//a > //b")
      assert {:ok, false} = XML.xpath(source, "//a[1] < //b")
      assert {:ok, false} = XML.xpath(source, "//a != //missing")
    end
  end

  test "a deeply overlapping search consumes a linear budget" do
    xml = String.duplicate("<g>", 180) <> "<i/>" <> String.duplicate("</g>", 180)
    {:ok, doc} = XML.decode(xml, max_depth: 200)
    assert {:ok, 1.0} = XML.xpath(doc, "count(//g//i)", max_operations: 900)

    assert {:error, [%{details: %{limit: :max_operations}}]} =
             XML.xpath(doc, "count(//g//i)", max_operations: 100)
  end
end
