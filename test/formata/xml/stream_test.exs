defmodule Formata.XML.StreamTest do
  use ExUnit.Case, async: true
  alias Formata.XML
  alias Formata.XML.Stream, as: XMLStream
  alias Formata.Error

  doctest Formata.XML.Stream

  @doc_bytes "\uFEFF<?xml version='1.0' encoding='utf-8'?>\r\n" <>
               "<!--pre--><?pi a>b?><r xmlns='urn:a' foo='&#13;>&amp;'>" <>
               "<雪>α&amp;😀\r\ntext</雪><![CDATA[T]]]]><!--tail--><e/></r><?end?>\r"

  test "every two-chunk split and single-byte chunks yield identical complete events" do
    assert {:ok, doc} = XML.decode(@doc_bytes)
    events = parse([@doc_bytes])
    assert Enum.all?(events, &match?({:ok, _}, &1))
    assert {:ok, {:declaration, doc.declaration}} == hd(events)
    assert {:ok, {:text, "α&😀\ntext"}} in events
    assert {:ok, {:cdata, %XML.CDATA{value: "T]]"}}} in events
    assert List.last(events) == {:ok, {:processing_instruction, hd(doc.epilog)}}

    for n <- 0..byte_size(@doc_bytes) do
      <<a::binary-size(^n), b::binary>> = @doc_bytes
      assert parse([a, "", b]) == events, "split at byte #{n}"
    end

    assert parse(bytes(@doc_bytes)) == events
  end

  test "a completed tag produces events without waiting for the next chunk" do
    assert {:ok, p} = XMLStream.new()
    assert {:ok, [{:start_element, root}], p} = XMLStream.feed(p, "<r>")
    assert {:ok, [], p} = XMLStream.feed(p, "x &am")
    assert {:ok, [{:text, "x & y"}, {:end_element, name}], p} = XMLStream.feed(p, "p; y</r>")
    assert name == root.name
    assert {:ok, []} = XMLStream.finish(p)
    assert {:error, [%Error{code: :syntax}]} = XMLStream.feed(p, "<extra/>")
  end

  test "fragment batching does not alter byte offsets or reference decoding" do
    text = String.duplicate("a😀&amp;\r\n", 500)
    input = "<r k='#{text}'>#{text}</r>"
    assert parse(bytes(input)) == parse([input])

    for bad <- [
          "x<r/>",
          "<r>雪\r\n &bad;</r>",
          "<r>\r<q a='&#xD800;'/></r>",
          "<r><a></b></r>",
          "<?xml version='1.0' ?><r/>x",
          "<r>abc<![CDATA[abc",
          "<r attr=\"a>",
          "<r><!--x--y--></r>",
          "<r>]]></r>",
          "<r><x:foo/></r>",
          "<r><r/>",
          "<r>\xFF</r>",
          "<r>\xC0\x80</r>",
          "<!DOCTYPE r><r/>"
        ] do
      assert {:error, [error]} = XML.decode(bad)
      assert {:error, [^error]} = List.last(parse(bytes(bad)))
    end
  end

  test "lexer errors point to the offending delimiter across lines and chunks" do
    for {prefix, suffix, line, column} <- [
          {"<a>\n<b\n x='3' ", "<c/>\n</a>", 3, 8},
          {"<a><!--x\r\n雪", "--o--></a>", 2, 2},
          {"<a>\n", "<!DOCTYPE x>", 2, 1}
        ] do
      input = prefix <> suffix
      assert {:error, [%Error{location: location}]} = error = XML.decode(input)
      assert location == %{line: line, column: column, offset: byte_size(prefix)}
      assert List.last(parse(bytes(input))) == error
    end

    assert {:error, [%Error{code: :invalid_character}]} = XML.decode("<a \xFF<")
  end

  test "truncation is reported at EOF, including incomplete tags and unclosed elements" do
    for prefix <- ["", " ", "<", "<x", "<x>", "<x>x", "<!--", "<x><![CDATA[", "<?pi"] do
      assert {:ok, p} = XMLStream.new()
      assert {:ok, _, p} = XMLStream.feed(p, prefix)

      assert {:error, [%Error{code: :incomplete, location: %{offset: offset}}]} =
               XMLStream.finish(p)

      assert offset == byte_size(prefix)
    end
  end

  test "bounds are cumulative and local to a parser" do
    limits = [max_nodes: 2, max_depth: 1, max_bytes: 11, max_attributes: 0]
    assert {:ok, p} = XMLStream.new(limits)
    assert {:ok, _, inner} = XMLStream.feed(p, "<r>")
    assert {:ok, _, done} = XMLStream.feed(inner, "<x/></r>")
    assert {:ok, []} = XMLStream.finish(done)
    assert {:error, [%Error{details: %{limit: :max_bytes}}]} = XMLStream.feed(done, " ")
    assert {:error, [%Error{details: %{limit: :max_nodes}}]} = XMLStream.feed(inner, "a<x/>")

    assert {:error, [%Error{details: %{limit: :max_attributes}}]} =
             XMLStream.feed(p, "<x y='1'/>")

    assert {:ok, _, other} = XMLStream.feed(p, "<a/>")
    assert {:ok, []} = XMLStream.finish(other)
  end

  test "stream finalizes its producer without reading past a syntax error or early halt" do
    for first <- ["<r></no>", "<r>"] do
      chunks =
        Stream.resource(
          fn -> 0 end,
          fn
            0 -> {[first], 1}
            _ -> flunk("read past stop")
          end,
          fn _ -> send(self(), :closed) end
        )

      [item] = chunks |> XMLStream.decode_stream() |> Enum.take(1)

      if first == "<r>",
        do: assert(match?({:ok, _}, item)),
        else: assert(match?({:error, _}, item))

      assert_received :closed
    end

    assert [{:error, [%Error{code: :invalid_chunk}]}] = parse([:xml_eof])

    assert [{:error, [%Error{code: :invalid_option}]}] =
             XMLStream.decode_stream([], unknown: true) |> Enum.to_list()
  end

  defp bytes(data), do: for(<<c <- data>>, do: <<c>>)
  defp parse(chunks), do: chunks |> XMLStream.decode_stream() |> Enum.to_list()
end
