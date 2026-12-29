defmodule Formata.XML.NamespacesTest do
  use ExUnit.Case, async: true

  alias Formata.XML.{Attribute, Name, Namespaces, Syntax}

  @xml "http://www.w3.org/XML/1998/namespace"
  @xmlns "http://www.w3.org/2000/xmlns/"

  test "name scanning follows XML 1.0 code point ranges, independently of Unicode categories" do
    for cp <- [0xC0, 0xD6, 0x370, 0x37D, 0x37F, 0x200C, 0x218F, 0x3001, 0xFFFD, 0x10000, 0xEFFFF] do
      name = <<cp::utf8>> <> "名_1.2-·́"
      assert Syntax.valid_ncname?(name)
      assert {^name, "/>"} = Syntax.take_name(name <> "/>")
    end

    for cp <- [0xD7, 0xF7, 0x37E, 0x200B, 0x2190, 0x3000, 0xF8FF, 0xFDD0, 0xF0000] do
      refute Syntax.valid_name?("a" <> <<cp::utf8>>)
    end

    for suffix <- ["1", "-", ".", "·", "\u0300", "\u203F", "\u2040"] do
      assert Syntax.valid_name?("n" <> suffix)
      assert {"", ^suffix} = Syntax.take_name(suffix)
    end

    assert Syntax.valid_name?("a:b:c")
    refute Syntax.valid_ncname?("a:b:c")
    assert {"a:b", <<255>>} = Syntax.take_name(<<"a:b", 255>>)
    refute Syntax.valid_name?(<<255>>)
    refute Syntax.valid_name?("")
  end

  test "XML characters exclude forbidden controls, invalid UTF-8 and surrogate values" do
    assert Syntax.valid_chars?("\t\n\r " <> <<0xD7FF::utf8, 0xE000::utf8, 0x10FFFF::utf8>>)
    assert Syntax.valid_chars?("")

    for cp <- [0, 8, 11, 12, 31, 0xD800, 0xDFFF, 0xFFFE, 0xFFFF, 0x110000] do
      refute Syntax.valid_char?(cp)
    end

    refute Syntax.valid_chars?(<<"ok", 0xED, 0xA0, 0x80>>)
    refute Syntax.valid_chars?(<<"ok", 0>>)
  end

  test "declarations apply to the entire tag and attributes retain order without defaulting" do
    attrs = [
      {"p:id", "namespaced"},
      {"xmlns", "urn:books"},
      {"id", "plain"},
      {"xml:lang", "zh"},
      {"xmlns:p", "urn:books"}
    ]

    assert {:ok, %Name{local: "book", uri: "urn:books", prefix: nil},
            [
              %Attribute{
                name: %Name{prefix: "p", local: "id", uri: "urn:books"},
                value: "namespaced"
              },
              %Attribute{name: %Name{prefix: nil, local: "id", uri: nil}, value: "plain"},
              %Attribute{name: %Name{prefix: "xml", local: "lang", uri: @xml}, value: "zh"}
            ], %{nil => "urn:books", "p" => "urn:books"}, scope} =
             Namespaces.resolve("book", attrs, Namespaces.initial())

    assert {:ok, %Name{local: "item", prefix: "p", uri: "urn:books"}, [], %{}, ^scope} =
             Namespaces.resolve("p:item", [], scope)
  end

  test "prefix shadowing and default undeclaration are local to the subtree" do
    outer = [{"xmlns", "urn:outer"}, {"xmlns:p", "urn:a"}]
    inner = [{"xmlns", ""}, {"xmlns:p", "urn:b"}]
    {:ok, _, [], _, parent} = Namespaces.resolve("root", outer, Namespaces.initial())

    assert {:ok, %Name{uri: nil}, [], %{nil => "", "p" => "urn:b"}, child} =
             Namespaces.resolve("child", inner, parent)

    assert {:ok, %Name{uri: nil}, [], %{}, _} = Namespaces.resolve("leaf", [], child)
    assert {:ok, %Name{uri: "urn:b"}, [], %{}, _} = Namespaces.resolve("p:leaf", [], child)
    assert {:ok, %Name{uri: "urn:a"}, [], %{}, _} = Namespaces.resolve("p:leaf", [], parent)
    assert {:ok, %Name{uri: "urn:outer"}, [], %{}, _} = Namespaces.resolve("leaf", [], parent)
  end

  test "reserved bindings, invalid QNames, and undeclared prefixes fail explicitly" do
    for declaration <- [
          {"xmlns", @xml},
          {"xmlns", @xmlns},
          {"xmlns:xmlns", "urn:test"},
          {"xmlns:p", @xmlns},
          {"xmlns:p", @xml},
          {"xmlns:p", ""},
          {"xmlns:p", "urn:a b"},
          {"xmlns", "urn:a\tb"},
          {"xmlns:xml", "urn:test"}
        ] do
      assert {:error, :invalid_namespace, _} =
               Namespaces.resolve("root", [declaration], Namespaces.initial())
    end

    assert {:ok, %Name{uri: @xml}, [], _, _} =
             Namespaces.resolve("xml:root", [{"xmlns:xml", @xml}], Namespaces.initial())

    for bad <- ["", "a:", ":b", "a:b:c", "a:1", "1:b", "ab\nc"] do
      assert {:error, :invalid_name, _} = Namespaces.resolve(bad, [], Namespaces.initial())

      assert {:error, :invalid_name, _} =
               Namespaces.resolve("root", [{bad, ""}], Namespaces.initial())
    end

    assert {:error, :invalid_namespace, _} =
             Namespaces.resolve("xmlns:a", [], Namespaces.initial())

    assert {:error, :unbound_prefix, _} = Namespaces.resolve("p:root", [], Namespaces.initial())

    assert {:error, :unbound_prefix, _} =
             Namespaces.resolve("root", [{"p:attr", "v"}], Namespaces.initial())
  end

  test "duplicate lexical attributes, declarations and expanded names are all rejected" do
    for attrs <- [
          [{"a", "1"}, {"a", "2"}],
          [{"xmlns", ""}, {"xmlns", "urn:b"}],
          [{"xmlns:n", "urn:a"}, {"xmlns:n", "urn:b"}],
          [{"xmlns:a", "urn:t"}, {"xmlns:b", "urn:t"}, {"a:n", "1"}, {"b:n", "2"}]
        ] do
      assert {:error, :duplicate_attribute, _} =
               Namespaces.resolve("r", attrs, Namespaces.initial())
    end
  end
end
