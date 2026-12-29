defmodule Formata.XML.ConformanceTest do
  use ExUnit.Case, async: true

  alias Formata.Error
  alias Formata.XML.{Attribute, CDATA, Comment, Document, Element, Name, ProcessingInstruction}

  # Original examples targeting XML 1.0 Fifth Edition and Namespaces in XML 1.0.
  # https://www.w3.org/TR/2008/REC-xml-20081126/
  # https://www.w3.org/TR/2009/REC-xml-names-20091208/
  @s3_uri "http://s3.amazonaws.com/doc/2006-03-01/"
  @s3 """
  <?xml version="1.0" encoding="UTF-8"?>
  <ListBucketResult xmlns="#{@s3_uri}">
    <KeyCount>2</KeyCount>
    <Contents><Key>雪/1&amp;2.txt</Key><Size>0</Size></Contents>
    <Contents><Key>&lt;draft&gt;</Key><Size>1024</Size></Contents>
    <IsTruncated>false</IsTruncated>
  </ListBucketResult>
  """
  @mixed """
  <?job render?><p xmlns="urn:doc" xmlns:x="urn:extra" x:id="&#x9;007">before <x:b>😀</x:b> &amp; \
  <![CDATA[<a>&b]]><!--note--><?mark page?> after</p><!--end-->
  """
  @normalization "<r raw='a\tb\r\nc\rd' refs='&#9;&#xA;&#13;'>a\r\nb\rc&#xD;d</r>"

  test "ListObjectsV2 retains all objects in order and leaves scalar typing to the consumer" do
    assert {:ok, %Document{root: root} = document} = Formata.decode(@s3, :xml)
    assert %Name{uri: @s3_uri, local: "ListBucketResult"} = root.name

    assert [
             %Element{name: %Name{local: "KeyCount"}, children: ["2"]},
             %Element{name: %Name{local: "Contents", uri: @s3_uri}, children: first},
             %Element{name: %Name{local: "Contents", uri: @s3_uri}, children: second},
             %Element{name: %Name{local: "IsTruncated"}, children: ["false"]}
           ] = Enum.filter(root.children, &is_struct(&1, Element))

    assert [
             %Element{name: %Name{local: "Key"}, children: ["雪/1&2.txt"]},
             %Element{name: %Name{local: "Size"}, children: ["0"]}
           ] = first

    assert [
             %Element{name: %Name{local: "Key"}, children: ["<draft>"]},
             %Element{name: %Name{local: "Size"}, children: ["1024"]}
           ] = second

    assert {:ok, bytes} = Formata.encode(document, :xml)
    assert {:ok, ^document} = Formata.decode(bytes, :xml)
  end

  test "content [43] interleaves text, elements, CDATA, comments and processing instructions" do
    assert {:ok, document} = Formata.XML.decode(@mixed)
    assert [%ProcessingInstruction{target: "job", data: "render"}] = document.prolog
    assert [%Comment{value: "end"}] = document.epilog

    assert [%Attribute{name: %Name{local: "id", uri: "urn:extra"}, value: "\t007"}] =
             document.root.attributes

    assert [
             "before ",
             %Element{name: %Name{uri: "urn:extra", local: "b"}, children: ["😀"]},
             " & ",
             %CDATA{value: "<a>&b"},
             %Comment{value: "note"},
             %ProcessingInstruction{target: "mark", data: "page"},
             " after"
           ] = document.root.children
  end

  test "§2.11 and §3.3.3 normalize literal whitespace before resolving character references" do
    assert {:ok, %{root: root}} = Formata.decode(@normalization, :xml)
    assert ["a\nb\nc\rd"] = root.children

    assert %{"raw" => "a b c d", "refs" => "\t\n\r"} =
             Map.new(root.attributes, &{&1.name.local, &1.value})
  end

  test "Char [2] and CharRef [66] agree at scalar boundaries" do
    for cp <- [9, 10, 13, 32, 0xD7FF, 0xE000, 0xFFFD, 0x10000, 0x10FFFF] do
      value = <<cp::utf8>>
      ref = "<r>&##{cp};&#x#{Integer.to_string(cp, 16)};</r>"
      assert {:ok, %{root: root}} = Formata.decode(ref, :xml)
      assert root.children == [value <> value]
    end

    for cp <- [0, 1, 8, 11, 12, 14, 31, 0xD800, 0xDFFF, 0xFFFE, 0xFFFF, 0x110000] do
      assert_invalid("<r>&##{cp};</r>")
      assert_invalid("<r a='&#x#{Integer.to_string(cp, 16)};'/>")
    end
  end

  test "rejects malformed XML productions and namespace constraint violations" do
    for input <- [
          # XMLDecl [23], VersionInfo [24], SDDecl [32].
          "<?xml encoding='UTF-8' version='1.0'?><r/>",
          "<?xml version='1.0'standalone='yes'?><r/>",
          "<?xml version='1.0' standalone='yes' encoding='UTF-8'?><r/>",
          # AttValue [10], CharData [14], Comment [15], PITarget [17], STag [40].
          "<r a='<'/>",
          "<r>not allowed ]]></r>",
          "<r><!--bad--comment--></r>",
          "<r><!--bad---></r>",
          "<r><?XmL bogus?></r>",
          "<r x='1'y='2'/>",
          # CharRef [66] and EntityRef [68].
          "<r>&#x;</r>",
          "<r>&#X41;</r>",
          "<r>&#+65;</r>",
          "<r>&#65</r>",
          "<r>&Amp;</r>",
          # Namespaces §3, §6.2 and §6.3.
          "<p:r/>",
          "<r xmlns:p='urn:a'><p:x xmlns:p=''/></r>",
          "<r xmlns:p='urn:a' xmlns:q='urn:a' p:v='1' q:v='2'/>"
        ] do
      assert_invalid(input)
    end
  end

  # Independent semantic comparison keeps normalization or escaping mistakes
  # shared by the encoder and decoder from passing a self-round-trip test.
  if is_nil(System.find_executable("python3")), do: @tag(skip: "python3 not found on PATH")
  @tag :python
  test "stdlib Expat via minidom observes the same XML before and after emission" do
    inputs = [
      @s3,
      @mixed,
      @normalization,
      "<r xmlns='urn:root' xmlns:p='urn:p' a='1' p:a='2'><s xmlns=''/></r>",
      "<r attr='&quot;&amp;&apos;&gt;&lt;'>&#xD;&amp;lt;]]&gt;</r>"
    ]

    pairs =
      for input <- inputs do
        assert {:ok, document} = Formata.decode(input, :xml)
        assert {:ok, emitted} = Formata.encode(document, :xml)
        [input, emitted]
      end

    script = ~S"""
    import json, sys
    from xml.dom import Node, minidom

    def tree(node):
        if node.nodeType == Node.DOCUMENT_NODE:
            return [tree(child) for child in node.childNodes]
        if node.nodeType == Node.ELEMENT_NODE:
            attrs = sorted((a.name, a.namespaceURI, a.value) for a in node.attributes.values())
            return (node.tagName, node.namespaceURI, attrs, [tree(c) for c in node.childNodes])
        return (node.nodeType, node.nodeName, node.data)

    for original, emitted in json.loads(sys.argv[1]):
        expected = tree(minidom.parseString(original.encode("utf-8")))
        actual = tree(minidom.parseString(emitted.encode("utf-8")))
        if expected != actual:
            sys.exit(f"{original!r}: expected {expected!r}, got {actual!r}")
    """

    {output, status} =
      System.cmd("python3", ["-I", "-c", script, JSON.encode!(pairs)], stderr_to_stdout: true)

    assert status == 0, output
  end

  defp assert_invalid(input) do
    assert {:error, [%Error{kind: :parse, format: :xml} | _]} = Formata.decode(input, :xml),
           "expected a structured parse error for #{inspect(input)}"
  end
end
