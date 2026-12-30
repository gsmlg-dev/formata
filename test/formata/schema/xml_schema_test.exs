defmodule Formata.Schema.XMLSchemaTest do
  use ExUnit.Case, async: true

  alias Formata.{Error, Schema, XML}
  alias Formata.Schema.XMLSchema

  doctest XMLSchema

  @xs "http://www.w3.org/2001/XMLSchema"
  @xsi "http://www.w3.org/2001/XMLSchema-instance"
  @count ~s(<xs:element name="count" type="xs:int"/>)

  defp xsd(body), do: ~s(<xs:schema xmlns:xs="#{@xs}">#{body}</xs:schema>)

  defp compile!(body) do
    assert {:ok, schema} = Schema.xml_schema(xsd(body))
    schema
  end

  defp invalid(xml, schema) do
    assert {:error, [%Error{kind: :validation, format: :xml, backend: XMLSchema} = error | _]} =
             Formata.validate(xml, schema)

    error
  end

  test "shared schema API preserves its source and accepts binaries, documents and standalone elements" do
    definition = xsd(@count)
    xml = "<count>007</count>"
    assert {:ok, definition_doc} = XML.decode(definition)
    assert {:ok, doc} = XML.decode(xml)
    opts = [max_components: 100]

    for source <- [definition, definition_doc, definition_doc.root] do
      assert :ok = Schema.check(:xml_schema, source)
      assert {:ok, schema} = Schema.compile(:xml_schema, source, opts)
      assert {:ok, ^schema} = Schema.xml_schema(source, opts)

      assert %Schema{
               kind: :xml_schema,
               dialect: :xsd_1_0,
               backend: XMLSchema,
               options: ^opts,
               source: ^source
             } = schema

      for data <- [xml, doc, doc.root] do
        assert :ok = Formata.validate(data, schema)

        assert {:error, [%Error{kind: :unsupported, code: :cast_unsupported}]} =
                 Formata.cast(data, schema)
      end

      invalid("<count> NaN </count>", schema)
      invalid("<other>7</other>", schema)
      assert :ok = Formata.validate("<count>-1</count>", schema)
    end

    assert {:ok, ^xml} = XML.encode(doc)
  end

  test "schema errors, instance parse errors and validation failures remain distinct" do
    for bad <- ["<xs:schema", "<schema/>", "<!DOCTYPE schema><schema/>", %{}] do
      assert {:error, [%Error{kind: :schema, format: :xml} | _]} =
               Schema.check(:xml_schema, bad)
    end

    schema = compile!(@count)

    for bad <- ["<count>1", <<255>>] do
      assert {:error, [%Error{kind: :parse, format: :xml} | _]} = Formata.validate(bad, schema)
    end

    assert {:error, [%Error{kind: :unsupported, code: :doctype}]} =
             Formata.validate("<!DOCTYPE count><count>1</count>", schema)

    assert invalid(%{"count" => 1}, schema).code == :invalid_input
    invalid("<count><x/></count>", schema)
    invalid(~s(<count extra="1">1</count>), schema)
    assert :ok = Formata.validate("<count>0<!--x--><![CDATA[1]]><?p?>2</count>", schema)
  end

  test "preparsed trees are checked for namespace consistency and XML limits" do
    assert {:ok, source} = XML.decode(xsd(@count))
    assert {:ok, schema} = Schema.xml_schema(source)
    assert {:ok, doc} = XML.decode(~s(<count xmlns:p="urn:p">1</count>))
    assert :ok = Formata.validate(doc.root, schema)

    assert {:error, [%Error{kind: :schema, code: :unbound_prefix}]} =
             Schema.xml_schema(%{source.root | namespaces: %{}})

    assert invalid(%{doc.root | children: [nil]}, schema).code == :unrepresentable

    assert {:error, [%Error{kind: :schema, code: :limit_exceeded}]} =
             Schema.xml_schema(source, max_depth: 0)

    assert {:error, [%Error{kind: :validation, code: :limit_exceeded}]} =
             Formata.validate(doc, schema, max_attributes: 0)
  end

  test "instance paths retain mixed node offsets and attribute order alongside the schema path" do
    body =
      ~s(<xs:element name="r"><xs:complexType><xs:sequence>) <>
        ~s(<xs:element name="item" maxOccurs="unbounded"><xs:complexType>) <>
        ~s(<xs:attribute name="label"/><xs:attribute name="n" type="xs:int"/>) <>
        "</xs:complexType></xs:element></xs:sequence></xs:complexType></xs:element>"

    schema = compile!(body)
    error = invalid(~s(<r> <!--x--><item/><?p?><item label="x" n="NaN"/></r>), schema)
    assert error.path == [:children, 4, :attributes, 1]

    assert error.schema_path == [
             :children,
             0,
             :children,
             0,
             :children,
             0,
             :children,
             0,
             :children,
             0,
             :children,
             1
           ]

    assert Exception.message(error) =~ "/children/4/attributes/1"
  end

  test "namespace bindings use lexical scope for schema references and expanded names for data" do
    source = """
    <schema xmlns="#{@xs}" targetNamespace="urn:sample" xmlns:v="urn:wrong">
      <attribute name="n" type="int" fixed="01"/>
      <element name="outer">
        <complexType>
          <sequence><element name="plain" type="string"/></sequence>
          <attribute xmlns:v="urn:sample" ref="v:n" use="required" fixed="+1"/>
        </complexType>
      </element>
    </schema>
    """

    assert {:ok, schema} = Schema.xml_schema(source)

    assert :ok =
             Formata.validate(
               ~s(<r:outer xmlns:r="urn:sample" r:n="1"><plain/></r:outer>),
               schema
             )

    invalid(~s(<r:outer xmlns:r="urn:sample" n="1"><plain/></r:outer>), schema)
    invalid(~s(<outer xmlns="urn:sample" xmlns:r="urn:sample" r:n="1"><plain/></outer>), schema)
    invalid(~s(<r:outer xmlns:r="urn:sample" r:n="2"><plain/></r:outer>), schema)
  end

  test "empty element defaults and normalized fixed values do not change the input" do
    schema =
      compile!("""
      <xs:element name="r">
        <xs:complexType>
          <xs:sequence>
            <xs:element name="qty" type="xs:int" default="007"/>
            <xs:element name="label" type="xs:token" fixed="a b"/>
          </xs:sequence>
          <xs:attribute name="enabled" type="xs:boolean" fixed="true"/>
          <xs:attribute name="currency" type="xs:token" default="USD"/>
        </xs:complexType>
      </xs:element>
      """)

    xml = ~s(<r enabled="1"><qty/><label>  a  b </label></r>)
    assert {:ok, doc} = XML.decode(xml)
    assert :ok = Formata.validate(doc, schema)
    assert {:ok, ^xml} = XML.encode(doc)
    assert :ok = Formata.validate("<r><qty>99</qty><label/></r>", schema)
    invalid("<r><label>a b</label></r>", schema)
    invalid("<r><qty> </qty><label/></r>", schema)
    invalid("<r><qty/><label>a c</label></r>", schema)
    invalid(~s(<r enabled="0"><qty/><label/></r>), schema)
  end

  test "xsi:nil requires permission, an empty element and no fixed value" do
    schema =
      compile!("""
      <xs:element name="a" nillable="true" type="xs:int"/>
      <xs:element name="b" nillable="true" type="xs:int" fixed="1"/>
      <xs:element name="c" type="xs:int"/>
      <xs:element name="d" nillable="true">
        <xs:complexType><xs:attribute name="id" type="xs:int" use="required"/></xs:complexType>
      </xs:element>
      """)

    assert :ok = Formata.validate(~s(<a xmlns:i="#{@xsi}" i:nil="true"><!--x--><?p?></a>), schema)
    assert :ok = Formata.validate(~s(<a xmlns:i="#{@xsi}" i:nil="0">12</a>), schema)
    invalid(~s(<a xmlns:i="#{@xsi}" i:nil="1">42</a>), schema)
    invalid(~s(<a xmlns:i="#{@xsi}" i:nil="yes">42</a>), schema)
    invalid(~s(<b xmlns:i="#{@xsi}" i:nil="true"/>), schema)
    invalid(~s(<c xmlns:i="#{@xsi}" i:nil="false">1</c>), schema)
    assert :ok = Formata.validate(~s(<d xmlns:i="#{@xsi}" i:nil="true" id="1"/>), schema)
    invalid(~s(<d xmlns:i="#{@xsi}" i:nil="true"/>), schema)
    invalid(~s(<d xmlns:i="#{@xsi}" i:nil="true" id="abc"/>), schema)
  end

  test "xsi:type only permits known compatible types and enforces the selected definition" do
    schema =
      compile!("""
      <xs:element name="record" type="Base"/>
      <xs:element name="open" type="xs:anyType"/>
      <xs:element name="num" type="xs:int"/>
      <xs:complexType name="More"><xs:complexContent><xs:extension base="Base">
        <xs:attribute name="v" use="required" type="xs:positiveInteger"/>
      </xs:extension></xs:complexContent></xs:complexType>
      <xs:complexType name="Base"/>
      <xs:complexType name="Other"/>
      """)

    assert :ok = Formata.validate(~s(<record xmlns:i="#{@xsi}" i:type="Base"/>), schema)
    assert :ok = Formata.validate(~s(<record xmlns:i="#{@xsi}" i:type="More" v="2"/>), schema)
    invalid(~s(<record xmlns:i="#{@xsi}" i:type="More"/>), schema)
    invalid(~s(<record xmlns:i="#{@xsi}" i:type="Other"/>), schema)
    invalid(~s(<record xmlns:i="#{@xsi}" i:type="z:Base"/>), schema)
    invalid(~s(<record xmlns:i="#{@xsi}" i:type="Absent"/>), schema)
    meta = ~s(xmlns:i="#{@xsi}" xmlns:t="#{@xs}")
    assert :ok = Formata.validate(~s(<open #{meta} i:type="t:int">2</open>), schema)
    invalid(~s(<open #{meta} i:type="t:int">x</open>), schema)
    assert :ok = Formata.validate(~s(<num #{meta} i:type="t:int">02</num>), schema)
    invalid(~s(<num #{meta} i:type="t:string">x</num>), schema)
  end

  test "instance schema hints cannot replace the compiled schema and external composition fails closed" do
    schema = compile!(@count)

    hint =
      ~s(xmlns:i="#{@xsi}" i:noNamespaceSchemaLocation="https://example.invalid/untrusted.xsd")

    assert :ok = Formata.validate(~s(<count #{hint}>12</count>), schema)
    invalid(~s(<count #{hint}>x</count>), schema)

    for component <- [
          ~s(<xs:import namespace="urn:other" schemaLocation="https://example.invalid/other.xsd"/>),
          ~s(<xs:redefine schemaLocation="other.xsd"/>),
          ~s(<xs:include schemaLocation="file:///example.invalid/other.xsd"/>)
        ] do
      assert {:error, [%Error{kind: :schema, code: :resolver_required}]} =
               Schema.check(:xml_schema, xsd(component))
    end

    for component <- [
          ~s|<xs:complexType name="T"><xs:assert test="false()"/></xs:complexType>|,
          ~s(<xs:element name="r"><xs:alternative type="xs:int"/></xs:element>)
        ] do
      assert {:error, [%Error{kind: :schema, code: :unsupported_component}]} =
               Schema.check(:xml_schema, xsd(component))
    end
  end

  test "recursive named element types compile without expanding the tree" do
    schema =
      compile!("""
      <xs:element name="root" type="Node"/>
      <xs:complexType name="Node">
        <xs:sequence><xs:element name="child" type="Node" minOccurs="0" maxOccurs="unbounded"/></xs:sequence>
        <xs:attribute name="n" type="xs:positiveInteger" use="required"/>
      </xs:complexType>
      """)

    xml = ~s(<root n="1"><child n="2"><child n="3"/></child><child n="4"/></root>)
    assert :ok = Formata.validate(xml, schema)
    invalid(String.replace(xml, ~s(n="3"), ~s(n="0")), schema)
    invalid(String.replace(xml, ~s(n="4"), ""), schema)

    assert {:error, [%Error{code: :limit_exceeded, details: %{limit: :max_operations}}]} =
             Formata.validate(xml, schema, max_operations: 1)

    assert :ok = Formata.validate(xml, schema)
  end

  test "eager compilation rejects unused invalid declarations and points to the failing component" do
    entries = [
      {:duplicate_declaration, @count},
      {:unresolved_reference, ~s(<xs:element name="r" type="Missing"/>)},
      {:invalid_qname, ~s(<xs:element name="r" type="missing:T"/>)},
      {:reference_cycle, ~s(<xs:simpleType name="T"><xs:restriction base="T"/></xs:simpleType>)}
    ]

    for {expected, declaration} <- entries do
      assert {:error, [%Error{kind: :schema, code: ^expected, schema_path: [:children, 2 | _]}]} =
               Schema.xml_schema(xsd(@count <> "<!--offset-->" <> declaration))
    end

    for invalid <- [
          ~s(<xs:element name="n" type="xs:int" default="abc"/>),
          ~s(<xs:element name="n" type="xs:int" fixed="1" default="1"/>),
          ~s(<xs:element name="n" type="xs:int" minOccurs="1"/>),
          ~s(<xs:element name="n" nillable="yes"/>),
          ~s(<xs:attribute name="n" type="xs:boolean" fixed="yes"/>),
          ~s(<xs:complexType name="T"><xs:attribute name="a" use="required" default="1"/></xs:complexType>),
          ~s(<xs:complexType name="T"><xs:sequence><xs:element name="a" minOccurs="2" maxOccurs="1"/></xs:sequence></xs:complexType>),
          ~s(<xs:complexType name="T"><xs:choice><xs:element name="x"/><xs:element name="x"/></xs:choice></xs:complexType>)
        ] do
      assert {:error, [%Error{kind: :schema} | _]} = Schema.xml_schema(xsd(invalid))
    end
  end

  test "XML limits and compile budgets are enforced independently" do
    source =
      xsd("""
      <xs:simpleType name="A"><xs:restriction base="B"/></xs:simpleType>
      <xs:simpleType name="B"><xs:restriction base="xs:token"/></xs:simpleType>
      <xs:element name="v" type="A"/>
      """)

    assert :ok = Schema.check(:xml_schema, source)

    for key <- [:max_components, :max_derivation_depth, :max_bytes, :max_nodes] do
      assert {:error, [%Error{code: :limit_exceeded} | _]} =
               Schema.xml_schema(source, [{key, 1}])
    end

    schema = compile!(@count)

    assert {:error, [%Error{code: :limit_exceeded}]} =
             Formata.validate("<count>1</count>", schema, max_bytes: 1)

    for opts <- [[max_components: 0], [max_derivation_depth: -1], [unknown: :allow]] do
      assert {:error, [%Error{kind: :unsupported, code: :invalid_option} | _]} =
               Schema.xml_schema(source, opts)
    end

    for opts <- [[max_operations: 0], [unknown: :allow], [max_components: 1]] do
      assert {:error, [%Error{kind: :unsupported, code: :invalid_option} | _]} =
               Formata.validate("<count>1</count>", schema, opts)
    end
  end

  test "max_derivation_depth applies to cached bases regardless of declaration order" do
    a = ~s(<xs:simpleType name="A"><xs:restriction base="xs:token"/></xs:simpleType>)
    b = ~s(<xs:simpleType name="B"><xs:restriction base="A"/></xs:simpleType>)

    for schema <- [xsd(a <> b), xsd(b <> a)] do
      assert {:error, [%Error{code: :limit_exceeded, details: %{limit: :max_derivation_depth}}]} =
               Schema.xml_schema(schema, max_derivation_depth: 1)

      assert {:ok, _} = Schema.xml_schema(schema, max_derivation_depth: 2)
    end
  end

  test "occurrence counts are bounded before conversion and never expanded" do
    decl = fn count ->
      xsd("""
      <xs:element name="r"><xs:complexType><xs:sequence>
        <xs:element name="x" type="xs:int" minOccurs="0" maxOccurs="#{count}"/>
      </xs:sequence></xs:complexType></xs:element>
      """)
    end

    assert {:ok, schema} = Schema.xml_schema(decl.("+000999999999999999999"))
    assert :ok = Formata.validate("<r><x>0</x><x>1</x></r>", schema)

    assert {:error, [%Error{code: :limit_exceeded}]} =
             Schema.xml_schema(decl.(String.duplicate("9", 20_000)))

    for count <- ["0-1", "++1", "-1", "10.0", ""] do
      assert {:error, [%Error{kind: :schema}]} = Schema.xml_schema(decl.(count))
    end
  end

  test "schema lists, unions and pattern restrictions compose across named references" do
    schema =
      compile!("""
      <xs:element name="values" type="Values"/>
      <xs:simpleType name="Values"><xs:list itemType="Value"/></xs:simpleType>
      <xs:simpleType name="Value"><xs:union memberTypes="Code xs:positiveInteger"/></xs:simpleType>
      <xs:simpleType name="Code"><xs:restriction base="xs:token">
        <xs:pattern value="[A-Z-[IO]]{2}"/>
      </xs:restriction></xs:simpleType>
      """)

    assert :ok = Formata.validate("<values>BC 7  XY  01</values>", schema)
    invalid("<values>BC IO</values>", schema)
    invalid("<values>BC 0</values>", schema)
  end

  test "distinct inline types with one expanded element name are inconsistent" do
    body = """
    <xs:element name="r"><xs:complexType><xs:sequence>
      <xs:element name="x"><xs:simpleType><xs:restriction base="xs:int"/></xs:simpleType></xs:element>
      <xs:element name="x"><xs:simpleType><xs:restriction base="xs:int"/></xs:simpleType></xs:element>
    </xs:sequence></xs:complexType></xs:element>
    """

    assert {:error, [%Error{code: :inconsistent_declaration}]} = Schema.xml_schema(xsd(body))
  end

  test "an empty complex type rejects text even if its sequence is explicit" do
    for content <- ["", "<xs:sequence/>", "<xs:all/>", ~s(<xs:choice minOccurs="0"/>)] do
      schema =
        compile!(
          ~s(<xs:element name="r"><xs:complexType>#{content}</xs:complexType></xs:element>)
        )

      assert :ok = Formata.validate("<r><!--ok--></r>", schema)
      invalid("<r> </r>", schema)
    end
  end

  test "the compilation budget counts generated pattern states" do
    source =
      xsd("""
      <xs:simpleType name="Code"><xs:restriction base="xs:string">
        <xs:pattern value="a{1000}"/>
      </xs:restriction></xs:simpleType>
      """)

    assert :ok = Schema.check(:xml_schema, source)

    assert {:error, [%Error{code: :limit_exceeded, details: %{limit: :max_components}}]} =
             Schema.xml_schema(source, max_components: 100)
  end
end
