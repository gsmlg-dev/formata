defmodule Formata.XML.StreamEncodingTest do
  use ExUnit.Case, async: true
  alias Formata.XML
  alias Formata.XML.Stream, as: S

  @bom_le <<255, 254>>
  @bom_be <<254, 255>>
  @bom_utf8 <<239, 187, 191>>
  @latin "<?xml version='1.0' encoding='ISO-8859-1'?>"
  @ascii "<?xml version='1.0' encoding='US-ASCII'?>"

  defp little(xml), do: :unicode.characters_to_binary(xml, :utf8, {:utf16, :little})
  defp big(xml), do: :unicode.characters_to_binary(xml, :utf8, {:utf16, :big})
  defp latin(xml), do: :unicode.characters_to_binary(xml, :utf8, :latin1)
  defp bytes(wire), do: for(<<b <- wire>>, do: <<b>>)
  defp events(chunks, opts \\ []), do: chunks |> S.decode_stream(opts) |> Enum.to_list()

  defp splits(wire) do
    Stream.map(0..byte_size(wire), fn i ->
      <<left::binary-size(^i), right::binary>> = wire
      [left, "", right]
    end)
  end

  defp assert_decoded(wire, utf8) do
    assert {:ok, doc} = XML.decode(utf8)
    assert XML.decode(wire) == {:ok, doc}
    expected = events([utf8])
    assert Enum.all?(expected, &match?({:ok, _}, &1))
    assert events(bytes(wire)) == expected

    for [left | _] = chunks <- splits(wire) do
      assert events(chunks) == expected, "split at byte #{byte_size(left)} of #{inspect(wire)}"
    end

    query = "//i | //i/@a | //i/text()"
    assert {:ok, [_ | _] = selected} = XML.xpath(doc, query)
    assert {:ok, plan} = S.compile_xpath(query)
    assert Enum.to_list(S.xpath(bytes(wire), plan)) == Enum.map(selected, &{:ok, &1})
  end

  defp assert_rejected(wire, code) do
    assert {:error, [%{code: ^code}]} = expected = XML.decode(wire)
    assert List.last(events(bytes(wire))) == expected
    assert List.last(Enum.to_list(S.xpath(bytes(wire), "//*"))) == expected

    for [left | _] = chunks <- splits(wire) do
      assert List.last(events(chunks)) == expected, "split at byte #{byte_size(left)}"
    end

    {:error, [error]} = expected
    error
  end

  test "BOM, encoding declaration, supplementary characters and CRLF can split at any byte" do
    body = "<r xmlns:p='urn:test'><i a='🦊'>A\r\n雪<![CDATA[😀]]>&amp;&#x1F600;</i><p:雪/></r>"
    head = "<?xml version='1.0' encoding='UTF-8' standalone='yes'?>"
    reference = head <> body
    wire = fn name -> String.replace(head, "UTF-8", name) <> body end

    for encoded <- [
          @bom_utf8 <> reference,
          @bom_le <> little(wire.("uTf-16")),
          @bom_be <> big(wire.("UTF-16")),
          little(wire.("utf-16le")),
          big(wire.("UTF-16BE"))
        ] do
      assert_decoded(encoded, reference)
    end

    assert_decoded(@bom_le <> little(body), body)
    assert_decoded(@bom_be <> big(body), body)
  end

  test "single-byte declarations switch the decoder before the first non-ASCII byte" do
    head = "<?xml\tversion = '1.0'\r\nencoding = \"iSo-8859-1\" ?>"
    body = "<r><!--û--><i a='À&amp;'>ÿ<![CDATA[é]]>&#x1F600;</i></r>"
    assert_decoded(latin(head <> body), String.replace(head, "iSo-8859-1", "UTF-8") <> body)

    ascii = @ascii <> "<r><i a='ab'>&#x96EA;</i></r>"
    assert_decoded(ascii, String.replace(ascii, "US-ASCII", "UTF-8"))
  end

  test "similar processing instructions and markup in comments never change encoding" do
    for prefix <- [
          "<?xml-stylesheet encoding='ISO-8859-1'?>",
          "<!--#{@latin}-->"
        ] do
      utf8 = prefix <> "<r><i>é</i></r>"
      assert_decoded(utf8, utf8)
      assert_rejected(latin(utf8), :invalid_character)
    end
  end

  test "partial signatures fail at the first byte and only one BOM is consumed" do
    for sig <- [<<239>>, <<239, 187>>, <<254>>, <<255>>] do
      assert assert_rejected(sig, :invalid_character).location.offset == 0
    end

    for {bom, root} <- [
          {@bom_utf8, "<r/>"},
          {@bom_be, big("<r/>")},
          {@bom_le, little("<r/>")}
        ] do
      assert assert_rejected(bom <> bom <> root, :syntax).location.offset == byte_size(bom)
    end
  end

  test "UTF-32 signatures are rejected even when the first bytes match a UTF-16 BOM" do
    for sig <- [<<0, 0, 254, 255>>, <<255, 254, 0, 0>>, <<0, 0, 0, ?<>>, <<?<, 0, 0, 0>>] do
      assert assert_rejected(sig, :unsupported_encoding).location.offset == 0
    end
  end

  test "declaration conflicts point at the original encoding field" do
    prefix = @bom_le <> little("<?xml version='1.0'\r\n")
    wire = prefix <> little("encoding='UTF-8'?><r/>")
    error = assert_rejected(wire, :unsupported_encoding)
    assert error.location == %{line: 2, column: 1, offset: byte_size(prefix)}
  end

  test "an encoding mismatch is terminal even across a split declaration" do
    for wire <- [
          @bom_utf8 <> @latin <> "<r/>",
          @bom_le <> little(@ascii <> "<r/>"),
          @bom_be <> big("<?xml version='1.0' encoding='UTF-16LE'?><r/>"),
          @bom_le <> little("<?xml version='1.0' encoding='UTF-16LE'?><r/>"),
          little("<?xml version='1.0' encoding='UTF-16BE'?><r/>"),
          big("<?xml version='1.0' encoding='UTF-16'?><r/>"),
          "<?xml version='1.0' encoding='UTF-16'?><r/>",
          "<?xml version='1.0' encoding='unknown'?><r/>"
        ] do
      assert_rejected(wire, :unsupported_encoding)
    end
  end

  test "truncation and illegal code units are never replaced with U+FFFD" do
    for {prefix, bad} <- [
          {@bom_le, <<0x3C>>},
          {@bom_be, <<0x00>>},
          {@bom_le <> little("<r>"), <<0x00, 0xDC>> <> little("</r>")},
          {@bom_be <> big("<r>"), <<0xD8, 0x00>> <> big("</r>")},
          {@bom_le <> little("<r/>"), <<0x00>>},
          {@bom_be <> big("<r/>"), <<0xD8, 0x00>>},
          {@bom_le <> little("<r>"), <<0x3D, 0xD8, 0x00>>},
          {@ascii <> "<r>", "é</r>"}
        ] do
      error = assert_rejected(prefix <> bad, :invalid_character)
      assert error.location.offset == byte_size(prefix)
    end
  end

  test "reference failures preserve original byte offsets and logical positions" do
    for {prefix, suffix} <- [
          {@bom_le <> little("<r>é\r\n😀"), little("&bad;</r>")},
          {@bom_be <> big("<r>é\r\n雪"), big("&bad;</r>")},
          {latin(@latin <> "<r>é\r\nÿ"), "&bad;</r>"}
        ] do
      error = assert_rejected(prefix <> suffix, :unknown_entity)
      assert error.location == %{offset: byte_size(prefix), line: 2, column: 2}
      assert error.path == ["r"]
    end
  end

  test "a pending surrogate pair can be resumed independently" do
    assert {:ok, parser} = S.new()
    prefix = @bom_be <> big("<r>") <> <<0xD8, 0x3D>>
    assert {:ok, [{:start_element, _}], pending} = S.feed(parser, prefix)
    assert {:error, [%{code: :invalid_character}]} = S.finish(pending)

    for {suffix, expected} <- [{0, "😀"}, {1, "😁"}] do
      assert {:ok, [{:text, ^expected}, {:end_element, _}], done} =
               S.feed(pending, <<0xDE, suffix>> <> big("</r>"))

      assert {:ok, []} = S.finish(done)
    end
  end

  test "document bytes include the BOM while token bytes count decoded UTF-8" do
    for {wire, token} <- [
          {@bom_utf8 <> "<r/>", 4},
          {@bom_le <> little("<r>雪雪</r>"), 6},
          {@bom_be <> big("<r>abcde</r>"), 5},
          {latin(@latin <> "<r>#{String.duplicate("é", 48)}</r>"), 96}
        ] do
      n = byte_size(wire)

      for chunks <- [[wire], bytes(wire)] do
        expected = events([wire])
        assert Enum.all?(expected, &match?({:ok, _}, &1))
        assert events(chunks, max_bytes: n, max_token_bytes: token) == expected

        assert {:error, [%{code: :limit_exceeded, details: %{limit: :max_bytes, actual: ^n}}]} =
                 List.last(events(chunks, max_bytes: n - 1))

        assert {:error, [%{code: :limit_exceeded, details: %{limit: :max_token_bytes}}]} =
                 List.last(events(chunks, max_token_bytes: token - 1))
      end
    end
  end

  test "the declaration limit is enforced before requesting a closing delimiter" do
    prefix = "<?xml" <> String.duplicate(" ", 60)

    for input <- [prefix, @bom_le <> little(prefix), big(prefix)] do
      chunks =
        Stream.concat(bytes(input), Stream.map([nil], fn _ -> flunk("read past limit") end))

      assert [{:error, [%{code: :limit_exceeded, details: %{limit: :max_token_bytes}}]}] =
               events(chunks, max_token_bytes: 64)
    end
  end

  test "XPath batches can straddle a surrogate pair even when a binary is fed whole" do
    # The first 8,192 bytes end with the high surrogate.
    prefix = "<r><i>" <> String.duplicate("a", 4088)
    wire = @bom_le <> little(prefix <> "😀</i></r>")
    assert [ok: value] = Enum.to_list(S.xpath(wire, "//i/text()"))
    assert value == String.duplicate("a", 4088) <> "😀"
  end

  test "early XPath termination closes the producer before reading more encoded bytes" do
    for {prefix, expected} <- [
          {@bom_le <> little("<r><i>😀</i>"), "😀"},
          {latin(@latin <> "<r><i>é</i>"), "é"}
        ] do
      chunks =
        Stream.resource(
          fn -> bytes(prefix) end,
          fn
            [part | rest] -> {[part], rest}
            [] -> flunk("read past completed element")
          end,
          fn _ -> send(self(), :closed) end
        )

      assert [{:ok, %XML.Element{children: [text]}}] = Enum.take(S.xpath(chunks, "//i"), 1)
      assert text == expected
      assert_received :closed
      refute_received :closed
    end
  end
end
