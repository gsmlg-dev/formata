defmodule Formata.Schema.XMLSchema.ParticleConformanceTest do
  use ExUnit.Case, async: true
  alias Formata.Schema

  defp compile(body, opts \\ []) do
    Schema.xml_schema(
      ~s(<xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">#{body}</xs:schema>),
      opts
    )
  end

  test "a local type can restrict its parent across an element boundary" do
    body = """
    <xs:complexType name="tree">
      <xs:sequence>
        <xs:element name="n" type="xs:int"/>
        <xs:element name="child" minOccurs="0">
          <xs:complexType><xs:complexContent>
            <xs:restriction base="tree">
              <xs:sequence><xs:element name="n" type="xs:int"/></xs:sequence>
            </xs:restriction>
          </xs:complexContent></xs:complexType>
        </xs:element>
      </xs:sequence>
    </xs:complexType>
    """

    root = ~s(<xs:element name="doc" type="tree"/>)

    for source <- [root <> body, body <> root] do
      assert {:ok, schema} = compile(source)
      assert :ok = Formata.validate("<doc><n>1</n><child><n>2</n></child></doc>", schema)

      assert {:error, _} =
               Formata.validate("<doc><n>1</n><child><n>2</n><child/></child></doc>", schema)

      assert {:error, [%{code: :limit_exceeded}]} = compile(source, max_derivation_depth: 1)
    end

    invalid =
      String.replace(
        body,
        ~s(<xs:sequence><xs:element name="n"),
        ~s(<xs:sequence><xs:element name="wrong")
      )

    assert {:error, [%{code: :invalid_derivation}]} = compile(invalid)
  end

  test "a recursive group is finite in the compiled schema and validates every level" do
    body = """
    <xs:group name="entry"><xs:sequence>
      <xs:element name="item">
        <xs:complexType>
          <xs:sequence><xs:group ref="entry" minOccurs="0" maxOccurs="unbounded"/></xs:sequence>
          <xs:attribute name="n" type="xs:positiveInteger" use="required"/>
        </xs:complexType>
      </xs:element>
    </xs:sequence></xs:group>
    """

    root =
      ~s(<xs:element name="r"><xs:complexType><xs:group ref="entry"/></xs:complexType></xs:element>)

    xml = "<r><item n='1'><item n='2'/><item n='3'><item n='4'/></item></item></r>"

    for source <- [body <> root, root <> body] do
      assert {:ok, schema} = compile(source)
      assert :ok = Formata.validate(xml, schema)

      assert {:error, [%{kind: :validation}]} =
               Formata.validate(String.replace(xml, "4", "0"), schema)

      assert {:error, [%{code: :limit_exceeded}]} =
               Formata.validate(xml, schema, max_operations: 1)
    end

    assert {:error, [%{code: :reference_cycle}]} =
             compile(
               ~s(<xs:group name="loop"><xs:sequence><xs:group ref="loop"/></xs:sequence></xs:group>)
             )
  end

  test "extensions resolve a group through a nested anonymous element" do
    body = """
    <xs:complexType name="base"><xs:sequence><xs:element name="n"/></xs:sequence></xs:complexType>
    <xs:group name="g"><xs:sequence>
      <xs:element name="x"><xs:complexType><xs:complexContent><xs:extension base="base">
        <xs:group ref="g" minOccurs="0"/>
      </xs:extension></xs:complexContent></xs:complexType></xs:element>
    </xs:sequence></xs:group>
    <xs:element name="r"><xs:complexType><xs:group ref="g"/></xs:complexType></xs:element>
    """

    assert {:ok, schema} = compile(body)
    assert :ok = Formata.validate("<r><x><n/><x><n/></x></x></r>", schema)
    assert {:error, _} = Formata.validate("<r><x><n/><x/></x></r>", schema)
  end

  test "attribute-only complex extension inherits the simple value and both attribute sets" do
    body = """
    <xs:complexType name="base">
      <xs:simpleContent><xs:extension base="xs:int">
        <xs:attribute name="q" type="xs:boolean" use="required"/>
      </xs:extension></xs:simpleContent>
    </xs:complexType>
    <xs:complexType name="derived">
      <xs:complexContent><xs:extension base="base">
        <xs:attribute name="unit" type="xs:string" use="required"/>
      </xs:extension></xs:complexContent>
    </xs:complexType>
    <xs:element name="n" type="derived"/>
    """

    assert {:ok, schema} = compile(body)
    assert :ok = Formata.validate("<n q='1' unit='s'>12</n>", schema)

    for xml <- ["<n unit='s'>1</n>", "<n q='0'>12</n>", "<n q='1' unit='s'>one</n>"] do
      assert {:error, _} = Formata.validate(xml, schema)
    end

    for part <- [
          ~s(<xs:sequence><xs:element name="x"/></xs:sequence>),
          ~s(<xs:choice><xs:any/></xs:choice>)
        ] do
      assert {:error, _} =
               compile(
                 String.replace(
                   body,
                   ~s(<xs:attribute name="unit"),
                   part <> ~s(<xs:attribute name="unit")
                 )
               )
    end
  end
end
