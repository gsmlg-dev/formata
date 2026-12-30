defmodule Formata.Schema.XMLSchema.DerivationTest do
  use ExUnit.Case, async: true

  alias Formata.Schema
  @xs "http://www.w3.org/2001/XMLSchema"
  @xsi "http://www.w3.org/2001/XMLSchema-instance"
  @base """
  <xs:complexType name="Base">
    <xs:sequence>
      <xs:element name="a" type="xs:integer" maxOccurs="3"/>
      <xs:element name="b" type="xs:string" minOccurs="0"/>
    </xs:sequence>
    <xs:attribute name="id" type="xs:int" use="required"/>
    <xs:attribute name="old" type="xs:string"/>
  </xs:complexType>
  """
  @model ~s(<xs:sequence><xs:element name="a" type="xs:positiveInteger"/></xs:sequence>)
  @root ~s(<xs:element name="r" type="Base"/>)
  @type_attr ~s(xmlns:xsi="#{@xsi}" xsi:type="Limited")

  defp xsd(body, attrs \\ ""), do: ~s(<xs:schema xmlns:xs="#{@xs}" #{attrs}>#{body}</xs:schema>)

  defp derived(method, body, base \\ "Base", name \\ "Limited") do
    """
    <xs:complexType name="#{name}">
      <xs:complexContent><xs:#{method} base="#{base}">#{body}</xs:#{method}></xs:complexContent>
    </xs:complexType>
    """
  end

  test "complex restrictions narrow occurrences, element and attribute types" do
    attrs = """
    <xs:attribute name="id" type="xs:short" use="required"/>
    <xs:attribute name="old" use="prohibited"/>
    """

    assert {:ok, s} =
             Schema.xml_schema(xsd(@root <> derived("restriction", @model <> attrs) <> @base))

    assert :ok = Formata.validate(~s(<r id="32768" old="1"><a>-1</a><a>2</a><b/></r>), s)
    assert :ok = Formata.validate(~s(<r #{@type_attr} id="3"><a>1</a></r>), s)

    for xml <- [
          ~s(<r #{@type_attr} id="3" old="1"><a>1</a></r>),
          ~s(<r #{@type_attr}><a>1</a></r>),
          ~s(<r #{@type_attr} id="32768"><a>1</a></r>),
          ~s(<r #{@type_attr} id="3"><a>-1</a></r>),
          ~s(<r #{@type_attr} id="3"><a>1</a><a>2</a></r>)
        ],
        do: assert({:error, [%{kind: :validation}]} = Formata.validate(xml, s))
  end

  test "restrictions cannot widen content models, drop required uses or add unrelated attributes" do
    for body <- [
          "",
          String.replace(@model, "positiveInteger", "string"),
          String.replace(@model, ~s(name="a"), ~s(name="a" maxOccurs="4")),
          String.replace(@model, ~s(name="a"), ~s(name="a" nillable="true")),
          @model <> ~s(<xs:attribute name="id" type="xs:int"/>),
          @model <> ~s(<xs:attribute name="id" use="prohibited"/>),
          @model <> ~s(<xs:attribute name="new"/>)
        ] do
      assert {:error, [%{code: :invalid_derivation}]} =
               Schema.xml_schema(xsd(@base <> derived("restriction", body)))
    end
  end

  test "simple content restriction inherits attributes and facets, extension appends uses" do
    body = """
    <xs:complexType name="Base"><xs:simpleContent>
      <xs:extension base="xs:positiveInteger"><xs:attribute name="unit" type="xs:string" use="required"/></xs:extension>
    </xs:simpleContent></xs:complexType>
    <xs:complexType name="Limited"><xs:simpleContent>
      <xs:restriction base="Base"><xs:maxInclusive value="10"/></xs:restriction>
    </xs:simpleContent></xs:complexType>
    """

    assert {:ok, s} = Schema.xml_schema(xsd(body <> @root))
    assert :ok = Formata.validate(~s(<r #{@type_attr} unit="m">10</r>), s)

    for value <- ["0", "11"],
        do: assert({:error, _} = Formata.validate(~s(<r #{@type_attr} unit="m">#{value}</r>), s))

    assert {:error, [%{code: :required}]} = Formata.validate(~s(<r #{@type_attr}>1</r>), s)
  end

  test "final and finalDefault reject disallowed derivations during compilation" do
    for {body, attrs} <- [
          {@base <> derived("restriction", @model), ~s(finalDefault="restriction")},
          {String.replace(@base, "<xs:complexType ", ~s(<xs:complexType final="#all" )) <>
             derived("extension", ""), ""},
          {~s(<xs:simpleType name="A" final="list"><xs:restriction base="xs:int"/></xs:simpleType><xs:simpleType name="L"><xs:list itemType="A"/></xs:simpleType>),
           ""}
        ] do
      assert {:error, [%{code: :invalid_derivation}]} = Schema.xml_schema(xsd(body, attrs))
    end
  end

  test "xsi:type follows the whole chain and respects element and type blocks" do
    model =
      derived("restriction", @model) <>
        derived("extension", ~s(<xs:attribute name="new"/>), "Limited", "Extended")

    xml = ~s(<r id="2" xmlns:xsi="#{@xsi}" xsi:type="Extended" new="yes"><a>1</a></r>)
    assert {:ok, s} = Schema.xml_schema(xsd(@base <> model <> @root))
    assert :ok = Formata.validate(xml, s)

    for body <- [
          String.replace(@root, "name=", ~s(block="extension" name=)) <> @base,
          String.replace(@base, "<xs:complexType ", ~s(<xs:complexType block="restriction" )) <>
            @root
        ] do
      assert {:ok, s} = Schema.xml_schema(xsd(body <> model))
      assert {:error, [%{code: :invalid_xsi_type}]} = Formata.validate(xml, s)
    end
  end

  test "abstract types require a concrete type, abstract elements cannot occur directly" do
    root = ~s(<xs:element name="r" type="Base"/><xs:element name="abs" abstract="true"/>)
    base = ~s(<xs:complexType name="Base" abstract="true"/>)
    assert {:ok, s} = Schema.xml_schema(xsd(root <> base <> derived("extension", "")))
    assert {:error, [%{code: :abstract_element}]} = Formata.validate(~s(<abs #{@type_attr}/>), s)
    assert {:error, [%{code: :abstract_type}]} = Formata.validate("<r/>", s)
    assert :ok = Formata.validate(~s(<r #{@type_attr}/>), s)
  end

  test "built-in derivation is directional" do
    assert {:ok, s} = Schema.xml_schema(xsd(~s(<xs:element name="n" type="xs:integer"/>)))
    xml = fn name -> ~s(<n xmlns:xsi="#{@xsi}" xmlns:xs="#{@xs}" xsi:type="xs:#{name}">1</n>) end
    assert :ok = Formata.validate(xml.("byte"), s)

    for name <- ["decimal", "string", "anyType"],
        do: assert({:error, [%{code: :invalid_xsi_type}]} = Formata.validate(xml.(name), s))
  end

  test "forward model and attribute group references retain independent occurrence bounds" do
    body = """
    <xs:element name="r"><xs:complexType>
      <xs:sequence><xs:group ref="pair"/><xs:group ref="pair" minOccurs="0" maxOccurs="2"/></xs:sequence>
      <xs:attributeGroup ref="outer"/>
    </xs:complexType></xs:element>
    <xs:group name="pair"><xs:sequence><xs:element name="a"/><xs:element name="b"/></xs:sequence></xs:group>
    <xs:attributeGroup name="outer"><xs:attributeGroup ref="inner"/></xs:attributeGroup>
    <xs:attributeGroup name="inner"><xs:attribute name="flag" type="xs:boolean" use="required"/></xs:attributeGroup>
    """

    assert {:ok, s} = Schema.xml_schema(xsd(body))

    for n <- 0..4 do
      result = Formata.validate(~s(<r flag="1">#{String.duplicate("<a/><b/>", n)}</r>), s)
      assert result == :ok == n in 1..3
    end

    assert {:error, [%{code: :required}]} = Formata.validate("<r><a/><b/></r>", s)
  end

  test "group cycles and misplaced supported components are invalid even when unused" do
    for group <- [
          ~s(<xs:group name="a"><xs:sequence><xs:group ref="a"/></xs:sequence></xs:group>),
          ~s(<xs:attributeGroup name="a"><xs:attributeGroup ref="a"/></xs:attributeGroup>)
        ],
        do: assert({:error, [%{code: :reference_cycle}]} = Schema.xml_schema(xsd(group)))

    for node <- [
          "<xs:any/>",
          ~s(<xs:element name="root" minOccurs="0"/>),
          ~s(<xs:complexType name="T"><xs:annotation/><xs:annotation/></xs:complexType>)
        ],
        do: assert({:error, [%{code: :invalid_schema}]} = Schema.xml_schema(xsd(node)))
  end

  test "restricting extended sequences flattens groups but preserves repeated choices" do
    a = ~s(<xs:element name="a"/>)
    b = ~s(<xs:element name="b"/>)
    c = ~s(<xs:element name="c"/>)
    base = ~s(<xs:complexType name="Base"><xs:sequence>#{a}</xs:sequence></xs:complexType>)
    extra = derived("extension", "<xs:sequence>#{b}#{c}</xs:sequence>")

    restricted =
      derived("restriction", "<xs:sequence>#{a}#{b}#{c}</xs:sequence>", "Limited", "Three")

    assert {:ok, _} = Schema.xml_schema(xsd(base <> extra <> restricted))

    repeated = ~s(<xs:element name="a" maxOccurs="2"/>)

    choice =
      ~s(<xs:complexType name="Base"><xs:choice maxOccurs="2">#{repeated}#{b}</xs:choice></xs:complexType>)

    restricted = derived("restriction", "<xs:sequence>#{repeated}#{b}</xs:sequence>")
    assert {:ok, _} = Schema.xml_schema(xsd(choice <> restricted))
  end

  test "only named complex types admit abstract, block or final" do
    for attr <- [~s(abstract="true"), ~s(block="extension"), ~s(final="#all")] do
      body = ~s(<xs:element name="r"><xs:complexType #{attr}/></xs:element>)
      assert {:error, [%{code: :invalid_schema}]} = Schema.xml_schema(xsd(body))
    end
  end

  test "an extension can add a previously prohibited attribute" do
    base =
      ~s(<xs:complexType name="Base"><xs:attribute name="v" use="prohibited"/></xs:complexType>)

    ext = derived("extension", ~s(<xs:attribute name="v" type="xs:int"/>))
    assert {:ok, s} = Schema.xml_schema(xsd(@root <> base <> ext))
    assert :ok = Formata.validate(~s(<r #{@type_attr} v="1"/>), s)
    assert {:error, _} = Formata.validate(~s(<r v="1"/>), s)
  end

  test "group depth limits also cover cached references in either declaration order" do
    for {a, b} <- [
          {~s(<xs:attributeGroup name="a"><xs:attribute name="x"/></xs:attributeGroup>),
           ~s(<xs:attributeGroup name="b"><xs:attributeGroup ref="a"/></xs:attributeGroup>)},
          {~s(<xs:group name="a"><xs:sequence><xs:element name="x"/></xs:sequence></xs:group>),
           ~s(<xs:group name="b"><xs:sequence><xs:group ref="a"/></xs:sequence></xs:group>)}
        ],
        source <- [xsd(a <> b), xsd(b <> a)] do
      assert {:error, [%{code: :limit_exceeded, details: %{limit: :max_derivation_depth}}]} =
               Schema.xml_schema(source, max_derivation_depth: 1)

      assert {:ok, _} = Schema.xml_schema(source, max_derivation_depth: 2)
    end
  end
end
