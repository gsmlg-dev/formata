defmodule Formata.Schema.XMLSchema.CatalogTest do
  use ExUnit.Case, async: true

  alias Formata.Schema

  @xs "http://www.w3.org/2001/XMLSchema"
  @xsi "http://www.w3.org/2001/XMLSchema-instance"

  defp schema(body, opts \\ []) do
    Schema.xml_schema(~s(<xs:schema xmlns:xs="#{@xs}">#{body}</xs:schema>), opts)
  end

  defp restrict(name, base, facets) do
    ~s(<xs:simpleType name="#{name}"><xs:restriction base="#{base}">#{facets}</xs:restriction></xs:simpleType>)
  end

  test "the XML namespace declarations require an explicit resolver and preserve their types" do
    import_xml = ~s(<xs:import namespace="http://www.w3.org/XML/1998/namespace"/>)

    root = """
    <xs:element name="row">
      <xs:complexType>
        <xs:attributeGroup ref="xml:specialAttrs"/>
      </xs:complexType>
    </xs:element>
    """

    resolver = fn %{
                    kind: :import,
                    namespace: "http://www.w3.org/XML/1998/namespace",
                    location: nil
                  } ->
      {:ok, Schema.XMLSchema.xml_namespace_schema()}
    end

    assert {:error, [%{code: :resolver_required}]} = schema(import_xml <> root)
    assert {:error, [%{code: :namespace_not_imported}]} = schema(root, resolver: resolver)
    assert {:ok, compiled} = schema(import_xml <> root, resolver: resolver)

    for attrs <- [
          ~s(xml:lang=""),
          ~s(xml:lang="zh-CN" xml:base="a/b" xml:space="preserve" xml:id="x")
        ] do
      assert :ok = Formata.validate("<row #{attrs}/>", compiled)
    end

    for attrs <- [~s(xml:lang="z_1"), ~s(xml:space="pre"), ~s(xml:id="1"), ~s(xml:misc="other")] do
      assert {:error, [%{kind: :validation}]} = Formata.validate("<row #{attrs}/>", compiled)
    end

    assert {:error, [%{code: :limit_exceeded}]} =
             schema(import_xml <> root, resolver: resolver, max_documents: 1)
  end

  test "schema namespaces reserve built-in types and instance attributes" do
    in_namespace = fn ns, body ->
      Schema.xml_schema(
        ~s(<xs:schema xmlns:xs="#{@xs}" targetNamespace="#{ns}">#{body}</xs:schema>)
      )
    end

    body =
      restrict("Count", "xs:int", ~s(<xs:minInclusive value="1"/>)) <>
        ~s(<xs:element name="count" type="xs:Count"/>)

    assert {:ok, s} = in_namespace.(@xs, body)
    assert :ok = Formata.validate(~s(<count xmlns="#{@xs}">1</count>), s)
    assert {:error, _} = Formata.validate(~s(<count xmlns="#{@xs}">0</count>), s)

    assert {:error, [%{code: :duplicate_declaration}]} =
             in_namespace.(@xs, restrict("int", "xs:string", ""))

    local = ~s(<xs:complexType name="T"><xs:attribute name="a"/></xs:complexType>)
    assert {:ok, _} = in_namespace.(@xsi, local)

    assert {:error, [%{code: :invalid_schema}]} =
             in_namespace.(@xsi, ~s(<xs:attribute name="a"/>))

    assert {:error, [%{code: :invalid_schema}]} =
             in_namespace.(
               @xsi,
               String.replace(local, "name=\"a\"", "name=\"a\" form=\"qualified\"")
             )
  end

  test "fixed facets survive intermediate restrictions and compare typed values" do
    parent =
      restrict("Base", "xs:integer", ~s(<xs:minInclusive value="01" fixed="1"/>)) <>
        restrict("Middle", "Base", ~s(<xs:maxInclusive value="10"/>))

    assert {:ok, _} =
             schema(parent <> restrict("OK", "Middle", ~s(<xs:minInclusive value="+1"/>)))

    for bound <- ~w(minInclusive minExclusive) do
      assert {:error, [%{code: :invalid_facet}]} =
               schema(parent <> restrict("Bad", "Middle", ~s(<xs:#{bound} value="2"/>)))
    end

    for {facet, before, after_value} <- [
          {"minLength", "1", "2"},
          {"whiteSpace", "replace", "collapse"}
        ] do
      assert {:error, [%{code: :invalid_facet}]} =
               schema(
                 restrict("Base", "xs:string", ~s(<xs:#{facet} value="#{before}" fixed="true"/>)) <>
                   restrict("Child", "Base", ~s(<xs:#{facet} value="#{after_value}"/>))
               )
    end

    for facet <- ~w(pattern enumeration) do
      assert {:error, [%{code: :invalid_schema}]} =
               schema(restrict("Bad", "xs:string", ~s(<xs:#{facet} value="a" fixed="false"/>)))
    end
  end

  test "the historical month syntax and pattern grammar are opt-in per compilation" do
    body =
      restrict("Month", "xs:gMonth", ~s(<xs:enumeration value="--03--Z"/>)) <>
        ~s(<xs:element name="date" type="Month"/>)

    assert {:error, [%{code: :invalid_facet}]} = schema(body)
    assert {:ok, old} = schema(body, lexical_mode: :legacy)
    assert :ok = Formata.validate("<date>--03Z</date>", old)
    assert :ok = Formata.validate("<date>--03--Z</date>", old)
    assert {:error, _} = Formata.validate("<date>--04--Z</date>", old)
    assert {:error, _} = Formata.validate("<date>--03---Z</date>", old)

    pattern = restrict("Text", "xs:string", ~s(<xs:pattern value="a{,2}"/>))
    assert {:ok, _} = schema(pattern, lexical_mode: :legacy)
    assert {:error, _} = schema(pattern)

    root = ~s(<xs:element name="root"/>)
    xml = ~s(<root xmlns:xsi="#{@xsi}" xmlns:t="#{@xs}" xsi:type="t:gMonth">--05--</root>)
    assert {:ok, old} = schema(root, lexical_mode: :legacy)
    assert :ok = Formata.validate(xml, old)
    assert {:ok, current} = schema(root)
    assert {:error, [%{code: :type}]} = Formata.validate(xml, current)
    assert {:error, [%{code: :invalid_option}]} = schema(root, lexical_mode: :old)
  end

  test "unparsed entity bindings apply to typed values, lists and defaults" do
    body = """
    <xs:element name="image" type="xs:ENTITY"/>
    <xs:element name="images">
      <xs:complexType><xs:attribute name="files" type="xs:ENTITIES" default="one two"/></xs:complexType>
    </xs:element>
    <xs:element name="other">
      <xs:simpleType><xs:union memberTypes="xs:int xs:ENTITY"/></xs:simpleType>
    </xs:element>
    """

    assert {:ok, compiled} = schema(body)
    opts = [unparsed_entities: MapSet.new(["one", "two"])]
    assert :ok = Formata.validate("<image>one</image>", compiled, opts)

    assert {:error, [%{code: :undeclared_entity}]} =
             Formata.validate("<image>one</image>", compiled)

    assert {:error, [%{code: :type}]} = Formata.validate("<image>a:b</image>", compiled, opts)
    assert {:error, _} = Formata.validate(~s(<images files=""/>), compiled, opts)
    assert {:error, [%{code: :undeclared_entity}]} = Formata.validate("<images/>", compiled)
    assert :ok = Formata.validate("<images/>", compiled, opts)
    assert :ok = Formata.validate("<other>42</other>", compiled)

    assert {:error, [%{code: :undeclared_entity}]} =
             Formata.validate("<other>one</other>", compiled)

    assert {:error, [%{code: :invalid_option}]} =
             Formata.validate("<images/>", compiled, unparsed_entities: [])
  end

  test "xsi:type can provide a missing root type only when explicitly enabled" do
    assert {:ok, s} = schema(~s(<xs:element name="n" type="xs:int"/>))
    opts = [allow_xsi_type_root: true]
    attrs = ~s(xmlns:xsi="#{@xsi}" xmlns:t="#{@xs}")
    xml = ~s(<e #{attrs} xsi:type="t:int">42</e>)
    assert {:error, [%{code: :unknown_element}]} = Formata.validate(xml, s)
    assert :ok = Formata.validate(xml, s, opts)
    assert {:error, [%{code: :unknown_element}]} = Formata.validate("<e/>", s, opts)

    for bad <- [
          ~s(<e #{attrs} xsi:type="t:int">x</e>),
          ~s(<e #{attrs} xsi:type="t:nosuch"/>),
          ~s(<n #{attrs} xsi:type="t:string">x</n>)
        ] do
      assert {:error, _} = Formata.validate(bad, s, opts)
    end
  end

  test "supplementary namespaces apply to strict wildcards, leaving validation independent of hints" do
    body = """
    <xs:element name="root"><xs:complexType>
      <xs:sequence><xs:any namespace="##other"/></xs:sequence>
    </xs:complexType></xs:element>
    """

    part = """
    <xs:schema xmlns:xs="#{@xs}" targetNamespace="urn:n">
      <xs:element name="n" type="xs:int"/>
    </xs:schema>
    """

    xml =
      ~s(<root xmlns:xsi="#{@xsi}" xsi:schemaLocation="urn:n elsewhere"><n xmlns="urn:n">1</n></root>)

    assert {:ok, primary} = schema(body)
    assert {:error, _} = Formata.validate(xml, primary)

    resolver = fn request ->
      send(self(), request)
      {:ok, part}
    end

    opts = [resolver: resolver, schema_locations: [{nil, "unused"}, {"urn:n", "n.xsd"}]]
    assert {:ok, s} = schema(body, opts)
    assert_received %{kind: :import, namespace: "urn:n", uri: "n.xsd"}
    assert :ok = Formata.validate(xml, s)

    assert {:error, [%{code: :type}]} =
             Formata.validate(~s(<root><n xmlns="urn:n">x</n></root>), s)

    refute_received %{kind: _}

    assert {:error, [%{code: :invalid_option}]} = schema(body, schema_locations: ["n.xsd"])

    assert {:error, [%{code: :resolver_required}]} =
             schema(body, schema_locations: [{"urn:n", "n.xsd"}])

    assert {:error, [%{code: :namespace_mismatch}]} =
             schema(body, resolver: resolver, schema_locations: [{"urn:m", "n.xsd"}])

    assert {:error, [%{code: :limit_exceeded}]} = schema(body, [max_documents: 1] ++ opts)
  end

  test "cache unavailable imports and includes but still require resolved references" do
    links = String.duplicate(~s(<xs:include schemaLocation="é.xsd"/>), 2)

    opts = [
      resolver: fn req ->
        send(self(), req.uri)
        :unavailable
      end
    ]

    assert {:ok, _} = schema(links, opts)
    assert_received "%C3%A9.xsd"
    refute_received _

    assert {:error, [%{code: :unresolved_reference}]} =
             schema(links <> ~s(<xs:element name="e" type="Missing"/>), opts)

    assert {:error, [%{code: :resolution_failed}]} =
             schema(links, resolver: fn _ -> {:error, :denied} end)

    assert {:error, [%{code: :resolution_failed}]} =
             schema(
               ~s(<xs:redefine schemaLocation="missing"><xs:group name="G"><xs:sequence/></xs:group></xs:redefine>),
               opts
             )
  end

  test "a prohibition inside an attribute group contributes no use to a restriction" do
    base = """
    <xs:complexType name="Base"><xs:attribute name="a" type="xs:int"/></xs:complexType>
    <xs:attributeGroup name="G"><xs:attribute name="a" use="prohibited"/></xs:attributeGroup>
    <xs:attributeGroup name="Nested"><xs:attributeGroup ref="G"/></xs:attributeGroup>
    <xs:element name="r">
      <xs:complexType><xs:complexContent><xs:restriction base="Base">
        <xs:attributeGroup ref="Nested"/>
      </xs:restriction></xs:complexContent></xs:complexType>
    </xs:element>
    """

    assert {:ok, grouped} = schema(base)
    assert :ok = Formata.validate(~s(<r a="4"/>), grouped)
    assert {:error, [%{code: :type}]} = Formata.validate(~s(<r a="oops"/>), grouped)

    direct =
      String.replace(
        base,
        ~s(<xs:attributeGroup ref="Nested"/>),
        ~s(<xs:attribute name="a" use="prohibited"/>)
      )

    assert {:ok, restricted} = schema(direct)
    assert {:error, [%{code: :prohibited}]} = Formata.validate(~s(<r a="4"/>), restricted)
  end

  test "wildcard attribute uses are separate from explicitly prohibited uses" do
    body = ~s(<xs:element name="e"><xs:complexType><xs:attribute name="a" use="prohibited"/>)
    tail = "</xs:complexType></xs:element>"
    assert {:ok, strict} = schema(body <> tail)
    assert {:error, _} = Formata.validate(~s(<e a="x"/>), strict)
    assert {:ok, lax} = schema(body <> ~s(<xs:anyAttribute processContents="lax"/>) <> tail)
    assert :ok = Formata.validate(~s(<e a="x"/>), lax)
  end

  test "appinfo and documentation validate anyURI source values without resolving them" do
    for tag <- ["appinfo", "documentation"] do
      annotate = fn uri ->
        ~s(<xs:annotation><xs:#{tag} source="#{uri}"/></xs:annotation>)
      end

      for uri <- ["", "a b", "file:///docs", "//host", "urn:notes", "雪/文档"] do
        assert {:ok, _} = schema(annotate.(uri), resolver: fn _ -> flunk("URI dereferenced") end)
      end

      for uri <- ["123foo:bar", "1http://host", "//", "%xz"] do
        assert {:error, [%{code: :invalid_schema}]} = schema(annotate.(uri))
      end

      assert {:error, [%{code: :limit_exceeded}]} =
               schema(annotate.(String.duplicate("x", 65_537)))
    end

    restriction = restrict("Uri", "xs:anyURI", ~s(<xs:enumeration value="//"/>))
    assert {:error, [%{code: :invalid_facet}]} = schema(restriction)
  end

  test "check annotation attributes and unknown components without classifying XSD 1.1 as an error in 1.0" do
    assert {:ok, _} =
             schema(~s(<xs:annotation><xs:documentation xml:lang="zh-CN"/></xs:annotation>))

    for invalid <- [
          ~s(<xs:annotation><xs:documentation xml:lang="1"/></xs:annotation>),
          ~s(<xs:annotation><xs:appinfo nope="x"/></xs:annotation>),
          ~s(<xs:unknown/>)
        ] do
      assert {:error, [%{code: :invalid_schema}]} = schema(invalid)
    end

    assert {:error, [%{code: :unsupported_component}]} = schema("<xs:assert/>")

    assert {:error, [%{code: :unresolved_reference}]} =
             schema(~s(<xs:element name="e" type="xs:nope"/>))
  end
end
