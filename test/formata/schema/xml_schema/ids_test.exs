defmodule Formata.Schema.XMLSchema.IDsTest do
  use ExUnit.Case, async: true

  alias Formata.{Error, Schema}

  @xs "http://www.w3.org/2001/XMLSchema"

  defp source(body), do: ~s(<xs:schema xmlns:xs="#{@xs}">#{body}</xs:schema>)

  defp compile!(body) do
    assert {:ok, schema} = Schema.xml_schema(source(body))
    schema
  end

  defp error(xml, schema, code) do
    assert {:error, [%Error{kind: :validation, code: ^code} = error]} =
             Formata.validate(xml, schema)

    assert is_list(error.schema_path)
    error
  end

  test "element and attribute IDs share one document scope, including forward references" do
    schema =
      compile!("""
      <xs:element name="r"><xs:complexType>
        <xs:sequence>
          <xs:element name="ref" type="xs:IDREF" minOccurs="0"/>
          <xs:element name="id" type="xs:ID" maxOccurs="unbounded"/>
        </xs:sequence>
        <xs:attribute name="key" type="xs:ID"/>
        <xs:attribute name="refs" type="xs:IDREFS"/>
      </xs:complexType></xs:element>
      """)

    valid = ~s(<r key="A" refs=" A 雪&#9;雪 "><ref> 雪 </ref><id>雪</id></r>)
    assert :ok = Formata.validate(valid, schema)
    error = error(~s(<r key="a"><id> a </id></r>), schema, :duplicate_id)
    assert error.path == [:children, 0]
    assert error.details.first_path == []
    error = error("<r><id>a</id><!--note--><id>a</id></r>", schema, :duplicate_id)
    assert error.path == [:children, 2]
    assert error.details.first_path == [:children, 0]
    error = error(~s(<r refs="A 雪"><id>雪</id></r>), schema, :unresolved_idref)
    assert error.details.name == {nil, "refs"}
    error("<r><ref>b</ref><id>B</id></r>", schema, :unresolved_idref)
    assert :ok = Formata.validate(valid, schema)
  end

  test "ID and IDREF require NCNames, IDREFS is a nonempty list" do
    for type <- ~w(ID IDREF IDREFS) do
      schema = compile!(~s(<xs:element name="r" type="xs:#{type}"/>))

      for name <- ["x:y", "1n", "-n", "🙂"] do
        error("<r>#{name}</r>", schema, :type)
      end

      if type == "IDREFS" do
        error("<r>  </r>", schema, :min_length)
        error("<r>a 1</r>", schema, :type)
      else
        error("<r>  </r>", schema, :type)
        error("<r>a b</r>", schema, :type)
      end
    end
  end

  test "defaulted references and derived ID types participate even without identity constraints" do
    schema =
      compile!("""
      <xs:simpleType name="code">
        <xs:restriction base="xs:ID"><xs:length value="2"/></xs:restriction>
      </xs:simpleType>
      <xs:element name="r"><xs:complexType>
        <xs:simpleContent><xs:extension base="code">
          <xs:attribute name="links" type="xs:IDREFS" default="aa aa"/>
        </xs:extension></xs:simpleContent>
      </xs:complexType></xs:element>
      """)

    assert :ok = Formata.validate("<r>aa</r>", schema)
    error("<r>bb</r>", schema, :unresolved_idref)
    error("<r>b</r>", schema, :length)
    assert :ok = Formata.validate(~s(<r links="bb">bb</r>), schema)
  end

  test "only the chosen union member contributes bindings, including in lists" do
    schema =
      compile!("""
      <xs:simpleType name="links">
        <xs:list>
          <xs:simpleType><xs:union memberTypes="xs:int xs:IDREF"/></xs:simpleType>
        </xs:list>
      </xs:simpleType>
      <xs:element name="r"><xs:complexType>
        <xs:attribute name="links" type="links"/>
        <xs:attribute name="id" type="xs:ID"/>
        <xs:attribute name="text">
          <xs:simpleType><xs:union memberTypes="xs:token xs:IDREF"/></xs:simpleType>
        </xs:attribute>
      </xs:complexType></xs:element>
      """)

    assert :ok = Formata.validate(~s(<r links="123 n n 2" id="n" text="missing"/>), schema)
    error(~s(<r links="123 a" id="b"/>), schema, :unresolved_idref)
  end

  test "ID and IDREF compare as strings in key and keyref tuples" do
    schema =
      compile!("""
      <xs:element name="r">
        <xs:complexType>
          <xs:attribute name="id" type="xs:ID"/>
          <xs:attribute name="ref" type="xs:IDREF"/>
          <xs:attribute name="text" type="xs:token"/>
        </xs:complexType>
        <xs:key name="key"><xs:selector xpath="."/><xs:field xpath="@id"/></xs:key>
        <xs:keyref name="ref" refer="key"><xs:selector xpath="."/><xs:field xpath="@ref"/></xs:keyref>
        <xs:keyref name="text" refer="key"><xs:selector xpath="."/><xs:field xpath="@text"/></xs:keyref>
      </xs:element>
      """)

    assert :ok = Formata.validate(~s(<r id="a" ref=" a " text="a"/>), schema)
    error(~s(<r id="a" text="b"/>), schema, :unresolved_keyref)
  end

  test "xsi:type activates ID checks even if no declared type is ID-derived" do
    schema =
      compile!("""
      <xs:element name="r"><xs:complexType>
        <xs:sequence><xs:element name="n" type="xs:NCName" maxOccurs="unbounded"/></xs:sequence>
      </xs:complexType></xs:element>
      """)

    open = ~s(<r xmlns:i="#{@xs}-instance" xmlns:x="#{@xs}">)
    id = ~s(<n i:type="x:ID">one</n>)
    ref = ~s(<n i:type="x:IDREF">one</n>)
    assert :ok = Formata.validate("#{open}#{ref}#{id}</r>", schema)
    error("#{open}#{id}#{id}</r>", schema, :duplicate_id)
    error("#{open}#{ref}<n>one</n></r>", schema, :unresolved_idref)
  end

  test "ID declarations cannot be defaulted or fixed and each type permits one ID attribute" do
    for invalid <- [
          ~s(<xs:element name="r" type="xs:ID" default="x"/>),
          ~s(<xs:attribute name="a" type="xs:ID" fixed="x"/>),
          """
          <xs:simpleType name="t"><xs:restriction base="xs:ID"/></xs:simpleType>
          <xs:complexType name="bad">
            <xs:attribute name="a" type="xs:ID"/>
            <xs:attribute name="b" type="t"/>
          </xs:complexType>
          """
        ] do
      assert {:error, [%Error{kind: :schema, code: :invalid_schema}]} =
               Schema.xml_schema(source(invalid))
    end
  end

  test "a union containing an ID member can have its own value constraint" do
    schema =
      compile!("""
      <xs:element name="r" fixed="a">
        <xs:simpleType><xs:union memberTypes="xs:int xs:ID"/></xs:simpleType>
      </xs:element>
      """)

    assert :ok = Formata.validate("<r>a</r>", schema)
    assert :ok = Formata.validate("<r/>", schema)
    error("<r>b</r>", schema, :fixed)
  end

  test "wildcard ID attributes cannot conflict with a declared use or another wildcard" do
    schema =
      compile!("""
      <xs:attribute name="i" type="xs:ID"/>
      <xs:attribute name="j" type="xs:ID"/>
      <xs:element name="r"><xs:complexType><xs:anyAttribute/></xs:complexType></xs:element>
      <xs:element name="s"><xs:complexType>
        <xs:attribute name="id" type="xs:ID"/>
        <xs:anyAttribute processContents="lax"/>
      </xs:complexType></xs:element>
      """)

    assert :ok = Formata.validate(~s(<r i="a"/>), schema)
    error(~s(<r i="a" j="b"/>), schema, :multiple_id_attributes)
    error(~s(<s i="a"/>), schema, :multiple_id_attributes)
  end

  test "repeated references still consume the operation budget" do
    schema =
      compile!("""
      <xs:element name="r"><xs:complexType>
        <xs:attribute name="id" type="xs:ID"/>
        <xs:attribute name="links" type="xs:IDREFS"/>
      </xs:complexType></xs:element>
      """)

    xml = ~s(<r id="a" links="#{String.duplicate("a ", 100)}"/>)
    assert :ok = Formata.validate(xml, schema)

    assert {:error, [%Error{code: :limit_exceeded, details: %{limit: :max_operations}}]} =
             Formata.validate(xml, schema, max_operations: 20)
  end
end
