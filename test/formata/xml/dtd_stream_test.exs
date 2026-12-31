defmodule Formata.XML.DTDStreamTest do
  use ExUnit.Case, async: true
  alias Formata.XML
  alias Formata.XML.Stream, as: S
  alias Formata.XML.DTD.AST

  @opts [dtd: :internal]
  @dtd """
       <!DOCTYPE r [
         <!-- ' ] > -->
         <?pi " ]> ?>
         <!ENTITY label "雪&#x1F98A;">
         <!ATTLIST i role CDATA '&label;'>
       ]>
       """
       |> String.trim_trailing()
  @body "<r><i>&label;<![CDATA[&label;]]><!--&label;--></i><i role='x'/></r>"

  defp bytes(wire), do: for(<<b <- wire>>, do: <<b>>)
  defp events(chunks, opts \\ @opts), do: S.decode_stream(chunks, opts) |> Enum.to_list()

  defp splits(wire) do
    Stream.map(0..byte_size(wire), fn i ->
      <<left::binary-size(^i), right::binary>> = wire
      [left, "", right]
    end)
  end

  test "DTD parsing is opt-in even for chunked input and stops as soon as disabled" do
    for opts <- [[], [dtd: :forbid]] do
      chunks =
        Stream.concat(bytes("<!DOCTYPE"), Stream.map([:next], fn _ -> flunk("overread") end))

      assert [{:error, [%{code: :doctype}]}] = events(chunks, opts)
      assert [{:error, [%{code: :doctype}]}] = S.xpath(chunks, "//i", opts) |> Enum.to_list()
    end
  end

  test "the document type event precedes the root and preserves source order" do
    input = "<?xml version='1.0'?><!--before-->" <> @dtd <> "<?after?>" <> @body
    assert {:ok, %{doctype: %AST{name: "r"} = dtd}} = XML.decode(input, @opts)
    expected = events([input])

    assert [
             ok: {:declaration, _},
             ok: {:comment, %{value: "before"}},
             ok: {:doctype, ^dtd},
             ok: {:processing_instruction, %{target: "after"}},
             ok: {:start_element, %{name: %{local: "r"}}},
             ok: {:start_element, item},
             ok: {:text, "雪🦊"},
             ok: {:cdata, %{value: "&label;"}},
             ok: {:comment, %{value: "&label;"}},
             ok: {:end_element, _},
             ok: {:start_element, second},
             ok: {:end_element, _},
             ok: {:end_element, _}
           ] = expected

    assert XML.attribute(item, "role") == "雪🦊"
    assert XML.attribute(second, "role") == "x"
    assert events(bytes(input)) == expected

    for [prefix | _] = chunks <- splits(input) do
      assert events(chunks) == expected, "split after byte #{byte_size(prefix)}"
    end
  end

  test "precompiled streaming paths see normalized values through arbitrary UTF-16 splits" do
    path = "//i[@role='雪🦊']/text()"
    xml = @dtd <> @body
    assert {:ok, doc} = XML.decode(xml, @opts)
    assert {:ok, ["雪🦊&label;"]} = XML.xpath(doc, path)
    assert {:ok, query} = S.compile_xpath(path)

    for {order, bom} <- [little: <<255, 254>>, big: <<254, 255>>] do
      wire = bom <> :unicode.characters_to_binary(xml, :utf8, {:utf16, order})
      assert events(bytes(wire)) == events([xml])
      assert [ok: "雪🦊&label;"] = S.xpath(bytes(wire), query, @opts) |> Enum.to_list()

      for [prefix | _] = chunks <- splits(wire) do
        assert S.xpath(chunks, query, @opts) |> Enum.to_list() == [ok: "雪🦊&label;"],
               "split after byte #{byte_size(prefix)}"
      end
    end
  end

  test "a markup replacement produces elements and supports early XPath termination" do
    dtd = """
    <!DOCTYPE r [
      <!ENTITY city "北京">
      <!ENTITY entry "<i>&city;</i>">
      <!ATTLIST i key CDATA "A">
    ]>
    """

    prefix = dtd <> "<r>&entry;<"
    wire = prefix <> "/r>"
    assert {:ok, doc} = XML.decode(wire, @opts)
    assert {:ok, [item]} = XML.xpath(doc, "//i[@key='A']")
    assert XML.text(item) == "北京"
    assert events(bytes(wire)) == events([wire])

    chunks =
      Stream.resource(
        fn -> bytes(prefix) end,
        fn
          [part | rest] -> {[part], rest}
          [] -> flunk("read past the completed entity")
        end,
        fn _ -> send(self(), :closed) end
      )

    assert [ok: ^item] = S.xpath(chunks, "//i[@key='A']", @opts) |> Enum.take(1)
    assert_received :closed
    refute_received :closed
  end

  test "a completed declaration is emitted before reading any root bytes" do
    assert {:ok, state} = S.new(@opts)
    assert {:ok, [{:doctype, %AST{name: "r"}}], ready} = S.feed(state, @dtd)
    assert {:ok, [{:start_element, _}, {:end_element, _}], done} = S.feed(ready, "<r/>")
    assert {:ok, []} = S.finish(done)

    assert {:ok, [{:start_element, _}, {:text, "雪🦊"}, {:end_element, _}], done} =
             S.feed(ready, "<r>&label;</r>")

    assert {:ok, []} = S.finish(done)
  end

  test "malformed documents produce the same terminal errors at every chunk boundary" do
    for input <- [
          "<!DOCTYPE r [<!-- ]> ' --x-->]><r/>",
          "<!DOCTYPE r [<?pi ]> ?><!ENTITY x 'abc",
          "<!DOCTYPE r [",
          "<r><!DOCTYPE r></r>",
          "<r/><!DOCTYPE r>",
          "<!DOCTYPE r><!DOCTYPE r><r/>",
          "<!DOCTYPE r><?xml version='1.0'?><r/>",
          "<!DOCTYPE r SYSTEM 'other.dtd'><r/>",
          "<!DOCTYPE r><r>&unknown;</r>"
        ] do
      assert {:error, [_]} = result = XML.decode(input, @opts)
      assert List.last(events(bytes(input))) == result
      assert S.xpath(bytes(input), "//r", @opts) |> Enum.to_list() |> List.last() == result

      for chunks <- splits(input), do: assert(List.last(events(chunks)) == result)
    end
  end

  test "DOCTYPE and token limits count decoded bytes and apply before a terminator" do
    wire = <<255, 254>> <> :unicode.characters_to_binary(@dtd <> @body, :utf8, {:utf16, :little})
    n = byte_size(@dtd)
    expected = events([@dtd <> @body])

    for key <- [:max_dtd_bytes, :max_token_bytes] do
      for chunks <- [[wire], bytes(wire)] do
        assert events(chunks, Keyword.put(@opts, key, n)) == expected

        assert [{:error, [%{code: :limit_exceeded, details: %{limit: ^key, actual: ^n}}]}] =
                 events(chunks, Keyword.put(@opts, key, n - 1))
      end

      chunks =
        Stream.concat(
          bytes("<!DOCTYPE r [<!--"),
          Stream.map([:next], fn _ -> flunk("overread") end)
        )

      assert [{:error, [%{code: :limit_exceeded, details: %{limit: ^key}}]}] =
               events(chunks, Keyword.put(@opts, key, 15))
    end
  end

  test "an over-limit DOCTYPE fails before a later malformed comment at every split" do
    for wire <- [
          "<!DOCTYPE r [<!--abcdefghijklmnop--x-->]><r/>",
          "<!DOCTYPE r [<!--abcdefghijklmnop-->]><r/>"
        ],
        {key, options} <- [
          {:max_dtd_bytes, [dtd: :internal, max_dtd_bytes: 17, max_token_bytes: 20]},
          {:max_token_bytes, [dtd: :internal, max_dtd_bytes: 20, max_token_bytes: 17]}
        ] do
      assert [{:error, [%{code: :limit_exceeded, details: %{limit: ^key, actual: 18}}]}] =
               expected = events([wire], options)

      for chunks <- splits(wire), do: assert(events(chunks, options) == expected)
      assert events(bytes(wire), options) == expected
    end
  end

  test "the entity reference budget is shared across elements and feed calls" do
    input = "<!DOCTYPE r [<!ENTITY e 'a'>]><r><i>&e;</i><i a='&e;'/></r>"
    opts = [dtd: :internal, max_entity_expansions: 1]

    assert {:error, [%{code: :limit_exceeded, details: %{limit: :max_entity_expansions}}]} =
             result = XML.decode(input, opts)

    for chunks <- [[input], bytes(input)] do
      assert List.last(events(chunks, opts)) == result
      assert S.xpath(chunks, "//i", opts) |> Enum.to_list() |> List.last() == result
    end
  end
end
