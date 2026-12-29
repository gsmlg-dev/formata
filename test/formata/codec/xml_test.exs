defmodule Formata.Codec.XMLTest do
  use ExUnit.Case, async: true
  alias Formata.{Codec, Error, XML}
  alias Formata.XML.{Document, Element, Name}

  doctest Formata.XML

  test "the facade works with :xml and the adapter, with no implicit map projection" do
    assert :xml in Codec.formats()
    assert Codec.fetch(:xml) == {:ok, Codec.XML}
    assert {:ok, %Document{} = doc} = Formata.decode("<item a='1'>02</item>", Codec.XML)
    assert {:ok, ~s(<item a="1">02</item>)} = Formata.encode(doc, :xml)
    assert {:ok, ~s(<item a="1">02</item>)} = Formata.encode(doc.root, Codec.XML)

    assert {:error, [%Error{kind: :encode, code: :unrepresentable}]} =
             Formata.convert("<item/>", :xml, :json)

    assert {:error, [%Error{code: :invalid_root}]} = Formata.convert("{}", :json, :xml)

    project = fn input -> {:ok, %{"quantity" => XML.text(input)}} end

    assert {:ok, ~s({"quantity":"02"})} =
             Formata.convert("<item>02</item>", :xml, :json, transforms: [project])

    wrap = fn %{"quantity" => value} ->
      {:ok, %Element{name: %Name{local: "item"}, children: [value]}}
    end

    assert {:ok, "<item>02</item>"} =
             Formata.convert(~s({"quantity":"02"}), :json, :xml, transforms: [wrap])
  end

  test "the built-in projections compose with convert and preserve ordered XML content" do
    input = ~s(<r xmlns="urn:r">02<a/><a/><!--c--><![CDATA[x]]>end</r>)
    assert {:ok, json} = Formata.convert(input, :xml, :json, transforms: [&XML.to_map/1])
    assert {:ok, ^input} = Formata.convert(json, :json, :xml, transforms: [&XML.from_map/1])
  end

  test "exact per-call limits count namespaces, open elements, text and miscellaneous nodes" do
    xml = "<!--c--><r xmlns='urn:r' id='1'><s/>text<![CDATA[a]]><?p?></r>"
    limits = [max_depth: 1, max_bytes: byte_size(xml), max_nodes: 6, max_attributes: 2]
    assert {:ok, _} = Formata.decode(xml, :xml, limits)

    for {key, value} <- limits do
      assert {:error, [%Error{kind: :parse, code: :limit_exceeded, details: %{limit: ^key}}]} =
               XML.decode(xml, [{key, value - 1}])
    end

    assert {:ok, _} = XML.decode("<r/>", max_depth: 0, max_nodes: 1, max_attributes: 0)

    assert {:error, [%Error{details: %{limit: :max_depth}}]} =
             XML.decode("<r><s/></r>", max_depth: 0)
  end

  test "errors identify the original byte offset and Unicode position, before normalization" do
    prefix = "\uFEFF<r>\r\n<内 a='😀"

    assert {:error,
            [
              %Error{
                kind: :parse,
                code: :unknown_entity,
                format: :xml,
                location: location,
                path: ["r"]
              }
            ]} = XML.decode(prefix <> "&unknown;'/></r>")

    assert location == %{line: 2, column: 8, offset: byte_size(prefix)}

    assert {:error,
            [%Error{code: :mismatched_tag, path: ["r", "内"], location: %{line: 3, column: 1}}]} =
             XML.decode("<r>\r<内>\r\n</r>")
  end

  test "rejects DTDs and entity declarations, leaving markup inside literals untouched" do
    for dtd <- [
          "<!DOCTYPE r>",
          "<!DOCTYPE r SYSTEM 'other.dtd'>",
          "<!DOCTYPE r [<!ENTITY local 'v'>]>"
        ] do
      assert {:error, [%Error{kind: :unsupported, code: :doctype}]} = XML.decode(dtd <> "<r/>")
    end

    assert {:ok, _} = XML.decode("<!-- <!DOCTYPE r> --><r><![CDATA[<!DOCTYPE x>]]></r>")
    assert {:error, [%Error{code: :unknown_entity}]} = XML.decode("<r>&unknown;</r>")
  end

  test "requires a single root and the declaration, if present, must precede everything except the BOM" do
    for input <- [
          "",
          "   ",
          "<?xml version='1.0'?>",
          " <r/>text",
          "<a/><b/>",
          "<r>&</r>",
          " <?xml version='1.0'?><r/>",
          "<!--a--><?xml version='1.0'?><r/>",
          "<r><?xml version='1.0'?></r>",
          "<r/>\uFEFF",
          "<![CDATA[x]]><r/>",
          "<r/>\x00",
          "<r a='\xFF'/>",
          "<r>\xED\xA0\x80</r>",
          "<r>\uFFFF</r>",
          "<r/>&#32;",
          "<r a='x<y'/>",
          "<r a='1' a='2'/>"
        ] do
      assert {:error, [%Error{format: :xml}]} = Formata.decode(input, :xml)
    end

    assert {:ok, _} = XML.decode("\uFEFF<?xml version='1.0'?><r/>")

    assert {:error, [%Error{code: :unsupported_encoding}]} =
             XML.decode("<?xml version='1.0' encoding='UTF-16'?><r/>")

    assert {:error, [%Error{code: :unsupported_version}]} =
             XML.decode("<?xml version='1.1'?><r/>")
  end

  test "unknown and invalid options are rejected for both directions" do
    for opts <- [
          [max_bytes: 0],
          [max_depth: -1],
          [max_nodes: :infinity],
          [max_attributes: 1.0],
          [dtd: true],
          [:bad]
        ] do
      assert {:error, [%Error{kind: :unsupported, code: :invalid_option}]} =
               XML.decode("<x/>", opts)

      assert {:error, [%Error{kind: :unsupported, code: :invalid_option}]} = XML.encode(nil, opts)
    end
  end
end
