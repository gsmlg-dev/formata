defmodule Formata.Schema.XMLSchema.WildcardTest do
  use ExUnit.Case, async: true

  alias Formata.{Error, Schema}

  @xsd "http://www.w3.org/2001/XMLSchema"
  @xsi "http://www.w3.org/2001/XMLSchema-instance"

  defp source(content, attrs \\ "") do
    ~s(<xs:schema xmlns:xs="#{@xsd}" #{attrs}>#{content}</xs:schema>)
  end

  defp root(model) do
    ~s(<xs:element name="r"><xs:complexType>#{model}</xs:complexType></xs:element>)
  end

  defp compile!(content, attrs \\ "") do
    assert {:ok, schema} = Schema.xml_schema(source(content, attrs))
    schema
  end

  defp invalid(xml, schema) do
    assert {:error, [%Error{kind: :validation, format: :xml} = error]} =
             Formata.validate(xml, schema)

    error
  end

  test "strict wildcards require declarations, except elements with a valid xsi:type" do
    schema =
      compile!("""
      <xs:element name="v" type="xs:int"/>
      <xs:attribute name="n" type="xs:positiveInteger"/>
      <xs:element name="r">
        <xs:complexType>
          <xs:sequence><xs:any/></xs:sequence>
          <xs:anyAttribute/>
        </xs:complexType>
      </xs:element>
      """)

    assert :ok = Formata.validate(~s(<r n="1"><v>2</v></r>), schema)
    invalid(~s(<r n="0"><v>2</v></r>), schema)
    invalid("<r><v>x</v></r>", schema)

    assert %{code: :unexpected_attribute, path: [:attributes, 0]} =
             invalid(~s(<r unknown="1"><v>2</v></r>), schema)

    assert %{code: :unknown_element, path: [:children, 1], schema_path: [_ | _]} =
             invalid("<r><!--offset--><unknown/></r>", schema)

    meta = ~s(xmlns:i="#{@xsi}" xmlns:x="#{@xsd}" i:type="x:int")
    assert :ok = Formata.validate(~s(<r><unknown #{meta}>7</unknown></r>), schema)
    invalid(~s(<r><unknown #{meta}>bad</unknown></r>), schema)
  end

  test "lax checks known descendants while skip ignores the complete wildcard subtree" do
    for mode <- ["lax", "skip"] do
      schema =
        compile!("""
        <xs:element name="v" type="xs:int"/>
        <xs:attribute name="n" type="xs:int"/>
        <xs:element name="r">
          <xs:complexType>
            <xs:sequence><xs:any processContents="#{mode}"/></xs:sequence>
            <xs:attribute name="must" type="xs:boolean" use="required"/>
            <xs:anyAttribute processContents="#{mode}"/>
          </xs:complexType>
        </xs:element>
        """)

      assert :ok =
               Formata.validate(
                 ~s(<r must="1" unknown="x"><wrapper><v>1</v></wrapper></r>),
                 schema
               )

      invalid("<r><wrapper/></r>", schema)
      invalid(~s(<r must="2"><wrapper/></r>), schema)

      for xml <- [
            ~s(<r must="0"><v>bad</v></r>),
            ~s(<r must="0" n="bad"><wrapper/></r>),
            ~s(<r must="0"><wrapper><v>bad</v></wrapper></r>)
          ] do
        if mode == "lax",
          do: invalid(xml, schema),
          else: assert(:ok = Formata.validate(xml, schema))
      end
    end
  end

  test "namespace constraints distinguish unqualified, target and other names" do
    for {namespace, accepted} <- [
          {"##any", ["", "t:", "a:", "b:"]},
          {"##other", ["a:", "b:"]},
          {"##local", [""]},
          {"##targetNamespace", ["t:"]},
          {"  ##local   urn:a ##targetNamespace urn:a ", ["", "a:", "t:"]},
          {"", []}
        ] do
      options = ~s(namespace="#{namespace}" processContents="skip")

      schema =
        compile!(
          root(~s(<xs:sequence><xs:any #{options}/></xs:sequence><xs:anyAttribute #{options}/>)),
          ~s(targetNamespace="urn:t")
        )

      for prefix <- ["", "t:", "a:", "b:"] do
        doc = fn attrs, child ->
          ~s(<t:r xmlns:t="urn:t" xmlns:a="urn:a" xmlns:b="urn:b" #{attrs}><#{child}v/></t:r>)
        end

        xml = doc.("", prefix)

        if prefix in accepted do
          assert :ok = Formata.validate(xml, schema)
          assert :ok = Formata.validate(doc.(~s(#{prefix}n="1"), prefix), schema)
        else
          invalid(xml, schema)
          if accepted != [], do: invalid(doc.(~s(#{prefix}n="1"), hd(accepted)), schema)
        end
      end
    end
  end

  test "without a target namespace ##other selects only qualified names" do
    schema =
      compile!(
        root("""
        <xs:sequence>
          <xs:any namespace="##targetNamespace" processContents="skip"/>
          <xs:any namespace="##other" processContents="skip"/>
        </xs:sequence>
        """)
      )

    assert :ok = Formata.validate(~s(<r><a/><b xmlns="urn:b"/></r>), schema)
    invalid("<r><a/><b/></r>", schema)
    invalid(~s(<r><a xmlns="urn:b"/><b xmlns="urn:b"/></r>), schema)
  end

  test "UPA checks explicit elements, namespace lists, broad wildcards and following particles" do
    for model <- [
          ~s(<xs:choice><xs:element name="x"/><xs:any/></xs:choice>),
          ~s(<xs:choice><xs:any namespace="##other"/><xs:any namespace="urn:b"/></xs:choice>),
          ~s(<xs:choice><xs:any namespace="##other"/><xs:any namespace="##any"/></xs:choice>),
          ~s(<xs:choice><xs:any namespace="urn:a urn:b"/><xs:any namespace="urn:b"/></xs:choice>),
          ~s(<xs:sequence><xs:any namespace="##local" minOccurs="0"/><xs:element name="x"/></xs:sequence>),
          ~s(<xs:sequence><xs:element name="x" maxOccurs="unbounded"/><xs:any/></xs:sequence>),
          ~s(<xs:sequence><xs:sequence minOccurs="2" maxOccurs="2"><xs:any maxOccurs="2"/></xs:sequence><xs:element name="x"/></xs:sequence>)
        ] do
      assert {:error, [%Error{kind: :schema, code: :ambiguous_content}]} =
               Schema.xml_schema(source(root(model)))
    end

    schema =
      compile!(
        root("""
        <xs:choice maxOccurs="unbounded">
          <xs:element name="x" type="xs:int"/>
          <xs:any namespace="##other" processContents="skip"/>
        </xs:choice>
        """)
      )

    assert :ok = Formata.validate(~s(<r><x>01</x><x xmlns="urn:a">bad</x></r>), schema)
    invalid("<r><x>bad</x></r>", schema)
  end

  test "named group references receive fresh positions and preserve the wildcard on retry" do
    group = """
    <xs:group name="G">
      <xs:sequence><xs:any namespace="urn:a" processContents="skip" maxOccurs="3"/></xs:sequence>
    </xs:group>
    """

    model = ~s(<xs:group ref="G" minOccurs="2" maxOccurs="2"/>)
    schema = compile!(group <> root(model))
    doc = fn count -> ~s(<r xmlns:a="urn:a">#{String.duplicate("<a:x/>", count)}</r>) end
    for n <- 2..6, do: assert(:ok = Formata.validate(doc.(n), schema))
    for n <- [0, 1, 7], do: invalid(doc.(n), schema)
    invalid("<r><x/><y/></r>", schema)

    assert {:error, [%Error{code: :limit_exceeded}]} =
             Formata.validate(doc.(2), schema, max_operations: 7)

    repeated = ~s(<xs:choice><xs:group ref="G"/><xs:group ref="G"/></xs:choice>)

    assert {:error, [%Error{code: :ambiguous_content}]} =
             Schema.xml_schema(source(group <> root(repeated)))
  end

  test "attribute group intersection and extension union keep the selected processContents" do
    schema =
      compile!("""
      <xs:attribute name="n" type="xs:int"/>
      <xs:attributeGroup name="A"><xs:anyAttribute namespace="##local urn:b" processContents="strict"/></xs:attributeGroup>
      <xs:complexType name="T">
        <xs:attributeGroup ref="A"/>
        <xs:anyAttribute namespace="##local urn:a" processContents="skip"/>
      </xs:complexType>
      <xs:element name="r" type="T"/>
      <xs:element name="s"><xs:complexType><xs:complexContent><xs:extension base="T">
        <xs:anyAttribute namespace="urn:a" processContents="lax"/>
      </xs:extension></xs:complexContent></xs:complexType></xs:element>
      """)

    assert :ok = Formata.validate(~s(<r n="bad"/>), schema)
    invalid(~s(<r xmlns:a="urn:a" a:k="1"/>), schema)
    invalid(~s(<r xmlns:b="urn:b" b:k="1"/>), schema)
    assert :ok = Formata.validate(~s(<s xmlns:a="urn:a" a:k="1" n="2"/>), schema)
    invalid(~s(<s n="bad"/>), schema)
    invalid(~s(<s xmlns:b="urn:b" b:k="1"/>), schema)
  end

  test "wildcard restrictions may narrow allowed namespaces and strengthen validation" do
    restrict = fn ns, process ->
      source("""
      <xs:complexType name="T">
        <xs:sequence><xs:any namespace="##other" processContents="lax"/></xs:sequence>
        <xs:anyAttribute namespace="##other" processContents="lax"/>
      </xs:complexType>
      <xs:complexType name="S"><xs:complexContent><xs:restriction base="T">
        <xs:sequence><xs:any namespace="#{ns}" processContents="#{process}"/></xs:sequence>
        <xs:anyAttribute namespace="#{ns}" processContents="#{process}"/>
      </xs:restriction></xs:complexContent></xs:complexType>
      """)
    end

    assert :ok = Schema.check(:xml_schema, restrict.("urn:a urn:b", "strict"))

    for {ns, process} <- [{"##any", "strict"}, {"##local", "lax"}, {"urn:a", "skip"}] do
      assert {:error, [%Error{kind: :schema}]} = Schema.xml_schema(restrict.(ns, process))
    end
  end

  test "extension of ##other must produce an expressible XSD 1.0 namespace" do
    attrs = ~s(targetNamespace="urn:t" xmlns:t="urn:t")

    extend = fn ns ->
      """
      <xs:complexType name="Base"><xs:anyAttribute namespace="##other" processContents="skip"/></xs:complexType>
      <xs:element name="r"><xs:complexType><xs:complexContent><xs:extension base="t:Base">
        <xs:anyAttribute namespace="#{ns}" processContents="skip"/>
      </xs:extension></xs:complexContent></xs:complexType></xs:element>
      """
    end

    assert {:error, [%Error{code: :invalid_schema}]} =
             Schema.xml_schema(source(extend.("##local"), attrs))

    qualified = compile!(extend.("##targetNamespace"), attrs)
    assert :ok = Formata.validate(~s(<t:r xmlns:t="urn:t" t:k="1"/>), qualified)
    invalid(~s(<t:r xmlns:t="urn:t" k="1"/>), qualified)

    any = compile!(extend.("##targetNamespace ##local"), attrs)
    assert :ok = Formata.validate(~s(<t:r xmlns:t="urn:t" k="1"/>), any)
  end

  test "malformed, misplaced, and over-budget wildcards fail at compile time" do
    for model <- [
          ~s(<xs:any/>),
          ~s(<xs:all><xs:any/></xs:all>),
          ~s(<xs:anyAttribute minOccurs="0"/>),
          ~s(<xs:anyAttribute><xs:annotation/><xs:annotation/></xs:anyAttribute>),
          ~s(<xs:anyAttribute/><xs:attribute name="x"/>),
          ~s(<xs:anyAttribute/><xs:anyAttribute/>),
          ~s(<xs:anyAttribute namespace="##any ##local"/>),
          ~s(<xs:sequence><xs:any namespace="##other urn:a"/></xs:sequence>),
          ~s(<xs:sequence><xs:any namespace="##all"/></xs:sequence>),
          ~s(<xs:sequence><xs:any processContents="accept"/></xs:sequence>),
          ~s(<xs:sequence><xs:any><xs:element name="e"/></xs:any></xs:sequence>)
        ] do
      assert {:error, [%Error{kind: :schema}]} = Schema.xml_schema(source(root(model)))
    end

    uris = Enum.map_join(1..32, " ", &"urn:ns#{&1}")

    assert {:error, [%Error{code: :limit_exceeded}]} =
             Schema.xml_schema(source(root(~s(<xs:anyAttribute namespace="#{uris}"/>))),
               max_components: 10
             )
  end
end
