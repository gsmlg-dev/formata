defmodule Formata.XML.EncoderTest do
  use ExUnit.Case, async: true

  alias Formata.Error
  alias Formata.XML

  alias Formata.XML.{
    Attribute,
    CDATA,
    Comment,
    Declaration,
    Document,
    Element,
    Name,
    ProcessingInstruction
  }

  defp root(children \\ []), do: %Element{name: %Name{local: "root"}, children: children}

  test "text and attributes preserve character references and XML whitespace" do
    text = "a\r\n\t\"'<&>]]>你好🙂"
    attr = %Attribute{name: %Name{local: "value"}, value: text}
    document = %Document{root: %{root([text]) | attributes: [attr]}}

    assert {:ok, iodata} = XML.encode_to_iodata(document)
    output = IO.iodata_to_binary(iodata)
    assert output =~ ~s(value="a&#xD;&#xA;&#x9;&quot;'&lt;&amp;&gt;]]&gt;你好🙂")
    assert output =~ "a&#xD;\n\t\"'&lt;&amp;&gt;]]&gt;你好🙂</root>"
    assert {:ok, ^output} = Formata.encode(document, :xml)
    assert {:ok, ^document} = XML.decode(output)
  end

  test "documents retain declarations, miscellaneous nodes and ordered mixed content" do
    pi = %ProcessingInstruction{target: "app", data: ~s(href="details")}
    comment = %Comment{value: "comment"}
    raw = %CDATA{value: "<raw>&"}
    empty = %Element{name: %Name{local: "n"}}

    doc = %Document{
      declaration: %Declaration{version: "1.0", encoding: "UTF-8", standalone: false},
      prolog: [pi, comment],
      root: root(["a", empty, "b", empty, raw, comment, pi]),
      epilog: [%ProcessingInstruction{target: "end", data: ""}]
    }

    assert {:ok, xml} = XML.encode(doc)
    assert xml =~ ~s(<?xml version="1.0" encoding="UTF-8" standalone="no"?>)
    assert xml =~ "<root>a<n/>b<n/><![CDATA[<raw>&]]><!--comment-->"
    assert String.ends_with?(xml, "</root><?end?>")
    assert {:ok, ^doc} = XML.decode(xml)
  end

  test "namespace declarations, prefixed attributes and default undeclaration" do
    child = %{root() | namespaces: %{nil => ""}}
    attr = %Attribute{name: %Name{local: "id", prefix: "p", uri: "urn:attr"}, value: "one"}

    doc = %Document{
      root: %Element{
        name: %Name{local: "root", uri: "urn:root"},
        namespaces: %{"p" => "urn:attr", nil => "urn:root"},
        attributes: [attr],
        children: [child]
      }
    }

    assert {:ok, xml} = XML.encode(doc)
    assert xml =~ ~s(<root xmlns="urn:root" xmlns:p="urn:attr" p:id="one"><root xmlns=""/></root>)
    assert {:ok, ^doc} = XML.decode(xml)
  end

  test "invalid bindings and duplicate expanded names fail before publication" do
    attr = %Attribute{name: %Name{local: "id", prefix: "p", uri: "urn:a"}, value: "id"}
    duplicate = %{attr | name: %{attr.name | prefix: "q"}}

    for invalid <- [
          %{root() | name: %Name{local: "a:b"}},
          %{root() | name: %Name{local: "a", prefix: "p", uri: "urn:a"}},
          %{root() | name: %Name{local: "a", uri: "urn:a"}},
          %{root() | namespaces: %{nil => "urn:a"}},
          %{root() | namespaces: %{"xml" => "urn:a"}},
          %{root() | namespaces: %{"p" => "urn:b"}, attributes: [attr]},
          %{
            root()
            | namespaces: %{"p" => "urn:a", "q" => "urn:a"},
              attributes: [attr, duplicate]
          },
          %{root() | namespaces: %{"a" => <<0>>}},
          %{root() | attributes: [%Attribute{name: %Name{local: "xmlns"}, value: "urn:a"}]}
        ] do
      assert {:error, [%Error{kind: :encode, format: :xml}]} = XML.encode(invalid)
    end
  end

  test "illegal raw delimiters and characters cannot produce malformed XML" do
    for invalid <- [
          %Comment{value: "--"},
          %Comment{value: "trailing-"},
          %Comment{value: "a\rb"},
          %CDATA{value: "x]]>y"},
          %CDATA{value: "a\rb"},
          %ProcessingInstruction{target: "XmL", data: ""},
          %ProcessingInstruction{target: "p:x", data: ""},
          %ProcessingInstruction{target: "instruction", data: " a"},
          %ProcessingInstruction{target: "instruction", data: "a?>b"},
          <<0>>,
          <<0xFF>>,
          nil
        ] do
      assert {:error, [%Error{kind: :encode, path: [:children, 1]}]} =
               XML.encode(root(["ok", invalid]))
    end
  end

  test "rejects text boundaries that cannot survive an XML round trip" do
    for children <- [[""], ["one", "two"], [root(), ""]] do
      assert {:error, [%Error{code: :unrepresentable}]} = XML.encode(root(children))
    end

    doc = %Document{root: root(["one", %CDATA{value: ""}, "two"])}
    assert {:ok, xml} = XML.encode(doc)
    assert {:ok, ^doc} = XML.decode(xml)
  end

  test "rejects arbitrary maps, malformed structs and misplaced nodes" do
    assert {:error, [%Error{code: :invalid_root}]} = XML.encode(%{"root" => "text"})

    for invalid <- [
          %Document{root: root(), prolog: ["text"]},
          %Document{root: root(), epilog: [root()]},
          %Document{root: root(), declaration: %Declaration{version: "1.1"}},
          %{root() | attributes: [false]},
          %{root() | namespaces: nil},
          %{root() | children: ["x" | :improper]},
          %{root() | name: %Name{local: <<0xFF>>}},
          %{root() | attributes: [%Attribute{name: %Name{local: "n"}, value: "\0"}]}
        ] do
      assert {:error, [%Error{kind: :encode}]} = XML.encode(invalid)
    end
  end

  test "charge the serialized bytes, every content node, element depth and declarations" do
    doc = %Document{
      prolog: [%Comment{value: "start"}],
      root: %{
        root(["&", root(), %CDATA{value: "x"}])
        | namespaces: %{"p" => "urn:test"},
          attributes: [%Attribute{name: %Name{local: "a"}, value: "v"}]
      }
    }

    assert {:ok, xml} = XML.encode(doc)
    exact = [max_bytes: byte_size(xml), max_nodes: 5, max_depth: 1, max_attributes: 2]
    assert {:ok, ^xml} = XML.encode(doc, exact)

    for {limit, value} <- exact do
      assert {:error, [%Error{kind: :encode, code: :limit_exceeded, details: %{limit: ^limit}}]} =
               XML.encode(doc, [{limit, value - 1}])
    end
  end

  test "escape across a chunk boundary inside a multibyte character" do
    text = String.duplicate("a", 8191) <> "界&" <> String.duplicate("<", 8192)
    assert {:ok, xml} = XML.encode(root([text]))
    assert {:ok, %Document{root: %Element{children: [^text]}}} = XML.decode(xml)

    assert {:error, [%Error{code: :limit_exceeded, details: %{limit: :max_bytes}}]} =
             XML.encode(root([text]), max_bytes: byte_size(text) * 2)
  end
end
