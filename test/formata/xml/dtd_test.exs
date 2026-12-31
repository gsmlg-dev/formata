defmodule Formata.XML.DTDTest do
  use ExUnit.Case, async: true
  doctest Formata.XML.DTD

  alias Formata.{Schema, XML}
  alias Formata.Schema.XMLInference
  alias Formata.XML.{CDATA, Comment, DTD, Element, XSLT}
  alias Formata.XML.DTD.AST
  alias Formata.XML.Stream, as: S

  defp decl(subset), do: "<!DOCTYPE r [" <> subset <> "]>"

  defp parse(subset, body, opts \\ []),
    do: XML.decode(decl(subset) <> body, [dtd: :internal] ++ opts)

  defp limit(result, key) do
    assert {:error, [%{code: :limit_exceeded, details: %{limit: ^key, actual: n, max: m}}]} =
             result

    assert n > m
  end

  test "standalone grammar, offsets, declarations and limits agree with whole XML" do
    d = decl("<!ELEMENT r (a|b)*><!ATTLIST r key ID #REQUIRED><!ENTITY e '雪'>")
    assert {:ok, %AST{name: "r", declarations: [el, attr, ent]} = ast} = DTD.parse(d)
    assert %AST.Element{model: {:zero_or_more, {:choice, [name: "a", name: "b"]}}} = el
    assert %AST.Attribute{element: "r", type: :id, default: :required} = attr
    assert %AST.Entity{value: "雪"} = ent
    assert binary_part(d, ent.value_offset, 3) == "雪"
    assert {:ok, %{doctype: ^ast}} = Formata.decode(d <> "<r/>", :xml, dtd: :internal)
    assert DTD.parse(d, max_dtd_bytes: byte_size(d)) == {:ok, ast}
    limit(DTD.parse(d, max_bytes: 3), :max_bytes)
    limit(DTD.parse(d, max_dtd_bytes: byte_size(d) - 1), :max_dtd_bytes)
    limit(DTD.parse(d, max_dtd_declarations: 2), :max_dtd_declarations)
    limit(DTD.parse(d, max_dtd_depth: 0), :max_dtd_depth)

    for bad <- [
          "",
          "<!DOCTYPE",
          "<!DOCTYPE x [",
          d <> "<r/>",
          d <> d,
          "<r/>",
          "<!DOCTYPE " <> <<255>> <> ">"
        ] do
      assert {:error, [_]} = DTD.parse(bad)
    end
  end

  test "the codec remains opt-in and rejects ambiguous or invalid options" do
    input = decl("") <> "<r/>"

    for opts <- [[], [max_dtd_bytes: 256], [dtd: :forbid]] do
      assert {:error, [%{kind: :unsupported, code: :doctype}]} = XML.decode(input, opts)
    end

    for opts <- [
          [dtd: true],
          [dtd: :all],
          [dtd: :internal, dtd: :forbid],
          [max_entity_expansions: -1],
          [max_dtd_bytes: nil],
          [max_entity_depth: 1.5],
          [max_entity_bytes: :infinity],
          [max_dtd_depth: -1],
          [max_dtd_declarations: -1]
        ] do
      assert {:error, [%{code: :invalid_option}]} = XML.decode(input, opts)
      assert {:error, [%{code: :invalid_option}]} = S.new(opts)
    end
  end

  test "entities can contain nested markup and inherit the use site's namespace bindings" do
    subset = """
    <!ENTITY line "a&part;b">
    <!ENTITY part "<p:i title='&word;'>&word;<!--&word;--><![CDATA[&word;]]></p:i>">
    <!ENTITY word "雪">
    <!ENTITY word "later">
    <!ENTITY nothing "">
    """

    body = "<r xmlns:p='urn:p'>x&line;y&nothing;z</r>"
    assert {:ok, doc} = parse(subset, body)
    assert ["xa", %Element{} = item, "byz"] = doc.root.children
    assert item.name.uri == "urn:p"
    assert XML.attribute(item, "title") == "雪"
    assert ["雪", %Comment{value: "&word;"}, %CDATA{value: "&word;"}] = item.children
    assert {:ok, expanded} = XML.encode(doc)
    refute String.contains?(expanded, "<!DOCTYPE")
    assert XML.decode(expanded) == {:ok, %{doc | doctype: nil}}
    assert {:ok, data} = XML.to_map(doc)
    assert XML.from_map(data) == {:ok, %{doc | doctype: nil}}
    assert {:ok, %{root: %{children: []}}} = parse(subset, "<r>&nothing;</r>")
  end

  test "attribute order, type normalization, first declarations and defaults precede namespaces" do
    subset = """
    <!ATTLIST r xmlns:p CDATA 'urn:items' p:i CDATA 'one' a NMTOKENS #IMPLIED>
    <!ATTLIST r a CDATA 'ignored' b CDATA #FIXED 'fixed' c ID #REQUIRED d CDATA 'last'>
    """

    assert {:ok, d} = parse(subset, "<r b='other' a='  x  y&#9;z  '><p:i/></r>")

    assert Enum.map(d.root.attributes, &{&1.name.local, &1.value}) ==
             [{"b", "other"}, {"a", "x y\tz"}, {"i", "one"}, {"d", "last"}]

    assert XML.attribute(d, {"urn:items", "i"}) == "one"
    assert [_] = XML.children(d, {"urn:items", "i"})
    assert {:ok, d} = parse(subset, "<r/>")
    assert XML.attribute(d, "b") == "fixed"
    assert XML.attribute(d, "a") == nil
    assert XML.attribute(d, "c") == nil

    assert {:error, [%{code: :duplicate_attribute}]} =
             parse(subset, "<r xmlns:q='urn:items' q:i='explicit'/>")
  end

  test "numeric references have separate declaration, text and attribute stages" do
    subset = """
    <!ENTITY cr "&#13;&#10;">
    <!ENTITY quoted "&quot;&apos;&lt;&#38;#x41;">
    <!ENTITY raw "<![CDATA[a&#13;b]]>">
    <!ENTITY alias "&later;">
    <!ENTITY later "OK">
    """

    assert {:ok, doc} = parse(subset, "<r x='&cr;&#13;&quoted;'>&cr;&quoted;&alias;&raw;!</r>")
    assert XML.attribute(doc, "x") == "  \r\"'<A"
    assert doc.root.children == ["\r\n\"'<AOKa\rb!"]
    assert {:ok, expanded} = XML.encode(doc)
    assert XML.decode(expanded) == {:ok, %{doc | doctype: nil}}
    assert {:ok, _} = parse("<!ENTITY lt '&#38;#60;'><!ENTITY gt '&#62;'>", "<r>&lt;&gt;</r>")
    assert {:error, [%{code: :syntax}]} = parse("<!ENTITY lt '&#60;'>", "<r/>")
    assert {:error, [%{code: :syntax}]} = parse("<!ENTITY amp 'wrong'>", "<r/>")
  end

  test "references in defaults must resolve at declaration time even on unused elements" do
    for subset <- [
          "<!ATTLIST i k CDATA '&late;'><!ENTITY late 'v'>",
          "<!ENTITY a '&late;'><!ATTLIST i k CDATA '&a;'><!ENTITY late 'v'>"
        ] do
      assert {:error, [%{code: :unknown_entity}]} = DTD.parse(decl(subset))
    end

    assert {:error, [%{code: :recursive_entity}]} =
             DTD.parse(decl("<!ENTITY a '&a;'><!ATTLIST r k CDATA '&a;'>"))
  end

  test "entity fragments cannot cross element or attribute boundaries" do
    for value <- [
          "<b>",
          "</r><r>",
          "<!--",
          "<b x='",
          "<?xml version='1.0'?>",
          "<b></c>",
          "<![CDATA["
        ] do
      assert {:error, [_]} = parse(~s(<!ENTITY e "#{value}">), "<r>&e;</r>")
    end

    assert {:error, [%{code: :syntax}]} = parse("<!ENTITY e '<a/>'>", "<r x='&e;'/>")
    assert {:error, [%{code: :syntax}]} = parse("<!ENTITY e '&#60;'>", "<r x='&e;'/>")
    assert {:error, [%{code: :unknown_entity}]} = parse("<!ENTITY e '&u;'>", "<r>&e;</r>")

    assert {:error, [%{code: :recursive_entity}]} =
             parse("<!ENTITY e '&f;'><!ENTITY f '&e;'>", "<r>&e;</r>")

    assert {:error, [%{code: :recursive_entity}]} =
             parse(~s(<!ENTITY e "<x a='&e;'/>">), "<r>&e;</r>")
  end

  test "entity failures point at the outer reference in original bytes" do
    prefix = decl("<!ENTITY a '&b;'><!ENTITY b '<x>'>") <> "<r>\r\n🦊"

    for order <- [:big, :little] do
      bom = if order == :big, do: <<254, 255>>, else: <<255, 254>>
      source = fn input -> bom <> :unicode.characters_to_binary(input, :utf8, {:utf16, order}) end
      input = source.(prefix <> "&a;</r>")
      assert {:error, [error]} = XML.decode(input, dtd: :internal)
      assert error.location == %{offset: byte_size(source.(prefix)), line: 2, column: 2}
      assert error.path == ["r"]
    end
  end

  test "shared budgets include nested, empty, default and markup replacements" do
    subset = "<!ENTITY a '&b;'><!ENTITY b '雪'><!ENTITY c ''>"
    body = "<r>&a;&c;</r>"

    assert {:ok, _} =
             parse(subset, body,
               max_entity_bytes: 6,
               max_entity_depth: 2,
               max_entity_expansions: 3
             )

    for {key, max} <- [max_entity_bytes: 5, max_entity_depth: 1, max_entity_expansions: 2] do
      limit(parse(subset, body, [{key, max}]), key)
    end

    limit(parse(subset, "<r k='&a;'/>", max_entity_depth: 1), :max_entity_depth)

    limit(
      parse("<!ATTLIST i x CDATA 'a'>", "<r><i/><i/></r>", max_entity_bytes: 3),
      :max_entity_bytes
    )

    limit(
      parse("<!ATTLIST i x CDATA ''>", "<r><i k='v'/></r>", max_attributes: 1),
      :max_attributes
    )

    limit(parse("<!ENTITY e '<c/>'>", "<r>&e;</r>", max_nodes: 1), :max_nodes)
    limit(parse("<!ENTITY e '<c/>'>", "<r>&e;</r>", max_depth: 0), :max_depth)
    assert {:ok, _} = parse(subset, "<r>x&b;&b;y</r>", max_nodes: 2)
    assert {:ok, _} = parse(subset, "<r>&amp;&#65;</r>", max_entity_expansions: 0)
  end

  test "external and parameter declarations never reach application resolvers" do
    for {source, code} <- [
          {"<!DOCTYPE r SYSTEM 'urn:x'>", :external_entity},
          {"<!DOCTYPE r PUBLIC '-//EXAMPLE//DTD R//EN' 'urn:x'>", :external_entity},
          {decl("<!ENTITY e SYSTEM 'urn:x'>"), :external_entity},
          {decl("<!ENTITY % e 'ok'>"), :unsupported_dtd},
          {decl("%module;"), :unsupported_dtd},
          {decl("<!NOTATION n SYSTEM 'urn:x'>"), :unsupported_dtd}
        ] do
      callback = fn _ -> send(self(), :unexpected_resolver_call) end
      assert {:error, [%{kind: :unsupported, code: ^code}]} = DTD.parse(source)

      assert {:error, [%{code: ^code}]} =
               XSLT.compile(source <> "<r/>", dtd: :internal, resolver: callback)

      refute_received :unexpected_resolver_call
    end
  end

  test "XSD schema, instance, inference and canonical output use expanded XML" do
    schema = """
    <!DOCTYPE xs:schema [<!ENTITY name 'r'>]>
    <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">
      <xs:element name="&name;" type="xs:int"/>
    </xs:schema>
    """

    instance = decl("<!ENTITY n '42'>") <> "<r>&n;</r>"
    assert {:ok, compiled} = Schema.xml_schema(schema, dtd: :internal)
    assert {:error, [%{code: :doctype}]} = Formata.validate(instance, compiled)
    assert :ok = Formata.validate(instance, compiled, dtd: :internal)
    assert {:ok, inferred} = XMLInference.compile(instance, dtd: :internal)
    assert :ok = Formata.validate("<r>42</r>", inferred)

    assert {:ok, ~s(<r name="one">42</r>)} =
             XML.canonicalize(
               decl("<!ENTITY n '42'><!ATTLIST r name CDATA 'one'>") <> "<r>&n;</r>",
               dtd: :internal
             )
  end
end
