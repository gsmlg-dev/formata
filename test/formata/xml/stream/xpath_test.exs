defmodule Formata.XML.Stream.XPathTest do
  use ExUnit.Case, async: true

  alias Formata.XML
  alias Formata.XML.{Attribute, Element, XPath}
  alias Formata.XML.Stream, as: S

  @xml """
  <?xml version="1.0"?><?before a?><!--outer--><r xmlns:f="urn:f">
    <g x="1" y="2" f:z="3"><i n="1">α<![CDATA[β]]>c</i><i n="2">t</i><i n="3"/>
    <g><i n="4">t</i><i n="4">t</i></g><i n="5"/>tail<!--x--><?p q?></g>
    <g><i n="6">x<![CDATA[]]>y</i><i n="7"><b/>z</i><i n="8"/></g>
    <f:i/><f:i xmlns:f="urn:other"><i xmlns="urn:f"/></f:i>
  </r><!--end--><?after b?>
  """
  @ns [namespaces: %{"p" => "urn:f"}]

  defp bytes(xml), do: for(<<x <- xml>>, do: <<x>>)
  defp collect(chunks, path, opts \\ []), do: chunks |> S.xpath(path, opts) |> Enum.to_list()

  test "forward paths preserve node identity and order for overlapping and duplicate matches" do
    {:ok, document} = XML.decode(@xml)
    chunks = bytes(@xml)

    for path <- [
          "/r",
          "r/g/i",
          "./r//i",
          "/r/g/*",
          "child::r/descendant::i",
          "//g//i",
          "//g//g//@*",
          "//*",
          "//node()",
          "//text()",
          "//comment()",
          "//processing-instruction()",
          "processing-instruction('before') | //processing-instruction('p')",
          "//i/@* | //i | //g | //@n | //i/text() | //i",
          "/r/g/node()[2]",
          "//g//i[1]",
          "//g/i[2]/text()",
          "//g[1]/i[2]",
          "//g[@x or @y]//i[not(@missing)][@n > 1][position() mod 2 = 1]/@n",
          "//i[@n = '4']",
          "//i[starts-with(@n, '5')]/@*",
          "//i[count(@*) = 1]/@n[. >= 3]",
          "//g/@*[position() > 1][1]",
          "//@*[local-name() = 'n']",
          "//g[@* != 1]",
          "//g[@* = @x]",
          "//g//i[2][1]/text()[contains(., 't')]",
          "//text()[normalize-space() = 'αβc']",
          "//text()[1]",
          "//p:*",
          "//p:i",
          "//@p:*",
          "//g[@p:z]",
          "//i[false()]"
        ] do
      assert {:ok, expected} = XML.xpath(document, path, @ns)
      expected = Enum.map(expected, &{:ok, &1})
      assert collect(chunks, path, @ns) == expected, path
      assert {:ok, compiled} = XPath.compile(path, @ns)
      assert collect([@xml], compiled) == expected, path
      assert {:ok, plan} = S.compile_xpath(compiled)
      assert collect([@xml], plan) == expected, path
    end
  end

  test "every split gives the same coalesced XPath text without changing captured CDATA" do
    xml = "<a>😀&amp;<![CDATA[y]]>z<!--x-->q<b/>ok</a>"
    assert {:ok, doc} = XML.decode(xml)
    assert {:ok, query} = S.compile_xpath("//text() | /a")

    for split <- 0..byte_size(xml) do
      <<a::binary-size(^split), b::binary>> = xml
      assert collect([a, "", b], query) == [ok: doc.root, ok: "😀&yz", ok: "q", ok: "ok"]
    end
  end

  test "emits attributes, shallow elements and completed subtrees without reading the next chunk" do
    for {first, query, options, kind} <- [
          {"<r><i id='a'>", "//i/@id", [], Attribute},
          {"<r><i id='a'>", "//i", [result: :shallow], Element},
          {"<r><i id='a'/>", "//i", [], Element}
        ] do
      input = guarded(first)
      result = S.xpath(input, query, options)
      refute_received :opened
      assert [{:ok, node}] = Enum.take(result, 1)
      assert is_struct(node, kind)
      assert_received :opened
      assert_received :closed
      refute_received :closed
    end
  end

  test "unsupported axes, future context and scalar expressions fail before input opens" do
    for query <- [
          "/",
          ".",
          "count(//i)",
          "(//i)[1]",
          "//i/..",
          "child::r/namespace::*",
          "//i[last()]",
          "//i[@x = $v]",
          "//i[normalize-space()]",
          "//i[. = 'x']",
          "//i[lang('en')]",
          "//i[id('x')]",
          "//i[b]",
          "//i[//q]",
          "//i[following::*]",
          "//i[text()='v']",
          "/r/descendant::i[1]",
          "//i | //j[last()]"
        ] do
      assert {:error, [%{code: :not_streamable}]} = error = S.compile_xpath(query)
      assert collect(guarded("<r/>"), query) == [error]
      refute_received :opened
    end

    assert [{:error, [%{code: :unbound_prefix}]}] = collect(guarded(""), "//p:r")
    refute_received :opened
  end

  test "bad options, chunks, truncated documents and parser errors are terminal" do
    for opts <- [
          [max_token_bytes: 0],
          [max_operations: -1],
          [max_match_nodes: 0],
          [result: nil],
          [max_depth: 1, max_depth: 2],
          [:invalid],
          nil
        ] do
      assert [{:error, [%{code: :invalid_option}]}] = collect(guarded(""), "//x", opts)
      refute_received :opened
    end

    assert [{:error, [%{code: :invalid_chunk}]}] = collect([:bad], "//*")
    assert [{:ok, %Element{}}, {:error, [%{code: :incomplete}]}] = collect(["<r><s/>"], "//s")
    assert [{:error, [%{code: :mismatched_tag}]}] = collect(guarded("<r></s>"), "//r")
    assert_received :closed
    assert [{:error, [%{code: :doctype}]}] = collect(["<!DOCTYPE r><r/>"], "//r")
  end

  test "raw token cap works at every byte boundary and on unfinished tokens" do
    for source <- ["<r attr='long'>", "<r>1234567890", "<r><![CDATA[x]]>", "<r><!--1234-->"] do
      for input <- [bytes(source), [source]] do
        assert [{:error, [%{code: :limit_exceeded, details: %{limit: :max_token_bytes}}]}] =
                 collect(input, "/r", max_token_bytes: 9)
      end
    end

    assert {:ok, parser} = S.new(max_token_bytes: 4)
    assert {:ok, _, parser} = S.feed(parser, "<r>1234")
    assert {:ok, _, _} = S.feed(parser, "</r>")
    assert {:error, [%{details: %{actual: 5, limit: :max_token_bytes}}]} = S.feed(parser, "5")
  end

  test "matching, text and subtree limits halt and release the upstream producer" do
    for {path, limit} <- [
          {"//s", :max_match_bytes},
          {"//s", :max_match_nodes},
          {"//s/text()", :max_string_bytes},
          {"//s", :max_operations},
          {"//s", :max_nodes},
          {"//s", :max_bytes}
        ] do
      input = guarded("<r><s>x<![CDATA[y]]>z</s></r>")

      assert [{:error, [%{code: :limit_exceeded, details: %{limit: ^limit}}]}] =
               collect(input, path, [{limit, 1}])

      assert_received :closed
    end
  end

  test "match limits reset at each outermost selection and include attributes" do
    xml = "<r><s attr='x'/><s attr='y'/></r>"
    assert [ok: _, ok: _] = collect([xml], "//s", max_match_nodes: 2, max_match_bytes: 6)

    assert [{:error, [%{details: %{limit: :max_match_nodes}}]}] =
             collect([xml], "//s", max_match_nodes: 1)

    assert [ok: _, ok: _] = collect([xml], "//s", max_match_nodes: 1, result: :shallow)
  end

  test "large input in a single chunk still yields before an invalid suffix" do
    input = "<r>" <> String.duplicate("<s id='x'/>", 4_000) <> "</bad>"
    assert [{:ok, %Attribute{value: "x"}}] = Enum.take(S.xpath([input], "//s/@id"), 1)
    assert {:error, [%{code: :mismatched_tag}]} = List.last(collect([input], "//s/@id"))
  end

  test "errors retain parser offsets for every chunk split including broken UTF-8" do
    for input <- [
          "<r><s/>雪<bad></r>",
          "<r><s/>😀&#xD800;</r>",
          "<r><s/>雪<!--invalid--comment--></r>",
          "<r><s/>雪\xF0\x9F</r>",
          "<r><s/>雪\x80</r>",
          "<r><s/>雪<![CDATA["
        ] do
      assert {:error, _} = error = XML.decode(input)

      for split <- 0..byte_size(input) do
        <<a::binary-size(^split), b::binary>> = input
        rows = collect([a, "", b], "//s")
        assert List.last(rows) == error
        assert Enum.count(rows, &match?({:error, _}, &1)) == 1
      end
    end
  end

  test "bounded text batches coalesce and reset at markup boundaries" do
    for n <- [255, 256, 257, 512, 513] do
      xml = "<r>" <> String.duplicate("<![CDATA[雪]]>", n) <> "<i/>after</r>"
      assert collect(xml, "/r/text()") == [ok: String.duplicate("雪", n), ok: "after"]
    end
  end

  test "selected attributes and processing instructions respect the string budget" do
    for path <- ["//@v", "//processing-instruction()"] do
      assert [{:error, [%{details: %{limit: :max_string_bytes}}]}] =
               collect("<r v='abcd'><?p abcd?></r>", path, max_string_bytes: 3)
    end

    assert [{:error, [%{code: :invalid_chunk}]}] = collect(nil, "//*")
    assert [{:error, [%{code: :invalid_chunk}]}] = collect(fn -> :unused end, "//*")
  end

  defp guarded(first) do
    Stream.resource(
      fn ->
        send(self(), :opened)
        0
      end,
      fn
        0 -> {[first], 1}
        _ -> flunk("read past stop")
      end,
      fn _ -> send(self(), :closed) end
    )
  end
end
