defmodule Formata.Schema.XMLSchema.IdentityTest do
  use ExUnit.Case, async: true

  alias Formata.{Error, Schema, XML}

  @xs "http://www.w3.org/2001/XMLSchema"
  @row """
  <xs:element name="row" minOccurs="0" maxOccurs="unbounded">
    <xs:complexType>
      <xs:sequence>
        <xs:element name="value" type="xs:decimal" minOccurs="0" maxOccurs="2"/>
      </xs:sequence>
      <xs:attribute name="id" type="xs:int"/>
      <xs:attribute name="group" type="xs:token" default="team"/>
    </xs:complexType>
  </xs:element>
  """

  defp source(rules, members \\ @row) do
    """
    <xs:schema xmlns:xs="#{@xs}">
      <xs:element name="r">
        <xs:complexType><xs:sequence>#{members}</xs:sequence></xs:complexType>
        #{rules}
      </xs:element>
    </xs:schema>
    """
  end

  defp compile!(source, opts \\ []) do
    assert {:ok, schema} = Schema.xml_schema(source, opts)
    schema
  end

  defp error(xml, schema, code) do
    assert {:error,
            [
              %Error{kind: :validation, code: ^code, backend: Schema.XMLSchema, format: :xml} =
                error
            ]} =
             Formata.validate(xml, schema)

    assert is_list(error.schema_path)
    error
  end

  @key """
  <xs:key name="rows">
    <xs:selector xpath="row"/>
    <xs:field xpath="@group"/>
    <xs:field xpath="@id"/>
  </xs:key>
  """

  test "compound keys use typed values and defaulted attributes without changing the instance" do
    schema = compile!(source(@key))
    assert :ok = Formata.validate(~s(<r><row id="7"/><row group="other" id="+007"/></r>), schema)
    xml = ~s(<r><row id="07"/><!--note--><row group=" team  " id="+7"/></r>)
    assert {:ok, doc} = XML.decode(xml)
    error = error(doc, schema, :duplicate_key)
    assert error.path == [:children, 2]
    assert error.details.first_path == [:children, 0]
    assert error.details.name == {nil, "rows"}
    assert {:ok, ^xml} = XML.encode(doc)
    error("<r><row/></r>", schema, :missing_key)
    assert :ok = Formata.validate(~s(<r><row id="7"/></r>), schema)
  end

  test "unique ignores incomplete tuples but checks every field for cardinality" do
    rules = """
    <xs:unique name="u">
      <xs:selector xpath="row"/>
      <xs:field xpath="@id"/>
      <xs:field xpath="value"/>
    </xs:unique>
    """

    schema = compile!(source(rules))
    assert :ok = Formata.validate(~s(<r><row id="1"/><row id="01"/><row/><row/></r>), schema)

    error(
      ~s(<r><row id="1"><value>1.0</value></row><row id="01"><value>1</value></row></r>),
      schema,
      :duplicate_unique
    )

    error("<r><row><value>1</value><value>1</value></row></r>", schema, :multiple_identity_fields)
  end

  test "keyref supports forward references, typed tuples, repeated matches and incomplete rows" do
    members =
      @row <>
        """
        <xs:element name="lookup" maxOccurs="unbounded">
          <xs:complexType>
            <xs:simpleContent><xs:extension base="xs:integer">
              <xs:attribute name="group" type="xs:token"/>
            </xs:extension></xs:simpleContent>
          </xs:complexType>
        </xs:element>
        """

    ref = """
    <xs:keyref name="ref" refer="rows">
      <xs:selector xpath="lookup"/>
      <xs:field xpath="@group"/>
      <xs:field xpath="."/>
    </xs:keyref>
    """

    schema = compile!(source(ref <> @key, members))

    assert :ok =
             Formata.validate(
               ~s(<r><row id="1"/><lookup group="team">+01</lookup><lookup group="team">1</lookup><lookup>8</lookup></r>),
               schema
             )

    error =
      error(~s(<r><row id="1"/><lookup group="other">1</lookup></r>), schema, :unresolved_keyref)

    assert error.path == [:children, 1]
    assert error.details.refer == {nil, "rows"}
    error(~s(<r><lookup group="team">1</lookup></r>), schema, :unresolved_keyref)
  end

  test "field unions and descendant paths deduplicate by node, not by value" do
    schema =
      compile!(
        source("""
        <xs:key name="k">
          <xs:selector xpath=" . // row | child :: row | * "/>
          <xs:field xpath=" .//value | ./child::value/. | value "/>
        </xs:key>
        """)
      )

    assert :ok = Formata.validate("<r><row><value>1</value></row></r>", schema)
    error("<r><row><value>1</value><value>1</value></row></r>", schema, :multiple_identity_fields)

    error(
      "<r><row><value>2</value></row><row><value>2.00</value></row></r>",
      schema,
      :duplicate_key
    )
  end

  test "element defaults, fixed attribute values and mixed attribute and element fields" do
    schema =
      compile!(
        source(
          """
          <xs:unique name="u">
            <xs:selector xpath=".//item"/>
            <xs:field xpath="."/>
            <xs:field xpath="attribute::flag | @flag"/>
          </xs:unique>
          """,
          """
          <xs:element name="item" default="1" maxOccurs="unbounded">
            <xs:complexType><xs:simpleContent><xs:extension base="xs:int">
              <xs:attribute name="flag" type="xs:boolean" fixed="1"/>
            </xs:extension></xs:simpleContent></xs:complexType>
          </xs:element>
          """
        )
      )

    assert :ok = Formata.validate("<r><item/><item>2</item></r>", schema)
    error(~s(<r><item/><item flag="true">01</item></r>), schema, :duplicate_unique)
  end

  test "namespace-qualified names use the XPath's local scope, unprefixed names stay unqualified" do
    schema =
      compile!("""
      <xs:schema xmlns:xs="#{@xs}" xmlns="urn:r" xmlns:t="urn:wrong" targetNamespace="urn:r">
        <xs:element name="r">
          <xs:complexType><xs:sequence>
            <xs:element name="row" maxOccurs="unbounded" form="qualified">
              <xs:complexType><xs:attribute name="id" form="qualified" type="xs:integer"/></xs:complexType>
            </xs:element>
            <xs:element name="foreign" type="xs:int" maxOccurs="unbounded"/>
          </xs:sequence></xs:complexType>
          <xs:key name="k">
            <xs:selector xmlns:t="urn:r" xpath="t:* | t:row"/>
            <xs:field xmlns:v="urn:r" xpath="@v:*"/>
          </xs:key>
          <xs:keyref name="ref" refer="k">
            <xs:selector xpath="foreign"/>
            <xs:field xpath="."/>
          </xs:keyref>
        </xs:element>
      </xs:schema>
      """)

    xml = ~s(<a:r xmlns:a="urn:r"><a:row a:id="01"/><foreign>1</foreign></a:r>)
    assert :ok = Formata.validate(xml, schema)
    error(String.replace(xml, ">1<", ">2<"), schema, :unresolved_keyref)
    error(String.replace(xml, ~s(a:id="01"), ""), schema, :missing_key)
  end

  test "local uniqueness and ancestor lookups use separate tables and suppress sibling conflicts" do
    schema =
      compile!(
        source(
          """
          <xs:keyref name="ref" refer="u">
            <xs:selector xpath="query"/>
            <xs:field xpath="."/>
          </xs:keyref>
          """,
          """
          <xs:element name="section" maxOccurs="unbounded">
            <xs:complexType><xs:sequence>
              <xs:element name="n" type="xs:int" maxOccurs="unbounded"/>
            </xs:sequence></xs:complexType>
            <xs:unique name="u"><xs:selector xpath="n"/><xs:field xpath="."/></xs:unique>
          </xs:element>
          <xs:element name="query" type="xs:int" minOccurs="0"/>
          """
        )
      )

    section = "<section><n>1</n></section>"
    assert :ok = Formata.validate("<r>#{section}<query>01</query></r>", schema)
    assert :ok = Formata.validate("<r>#{section}#{section}</r>", schema)
    error("<r>#{section}#{section}#{section}<query>1</query></r>", schema, :unresolved_keyref)
    error("<r><section><n>1</n><n>01</n></section></r>", schema, :duplicate_unique)
  end

  test "nillable declarations cannot provide key values, and nil is absent from unique" do
    rules = """
    <xs:key name="k">
      <xs:selector xpath="n"/>
      <xs:field xpath="."/>
    </xs:key>
    """

    members = ~s(<xs:element name="n" nillable="true" type="xs:int" maxOccurs="unbounded"/>)
    schema = compile!(source(rules, members))
    # Structures §3.11.4, 4.2.3 applies even when xsi:nil is absent.
    error("<r><n>5</n></r>", schema, :nillable_key)
    xml = ~s(<r xmlns:i="#{@xs}-instance"><n i:nil="true"/><n i:nil="1"/></r>)
    error(xml, schema, :missing_key)
    unique = compile!(source(String.replace(rules, "key", "unique"), members))
    assert :ok = Formata.validate(xml, unique)
    error("<r><n>1</n><n>1</n></r>", unique, :duplicate_unique)
  end

  test "a field cannot select a complex node without a simple value" do
    schema =
      compile!(
        source(
          ~s(<xs:unique name="u"><xs:selector xpath="row"/><xs:field xpath="."/></xs:unique>)
        )
      )

    error("<r><row/></r>", schema, :invalid_identity_field)
  end

  test "a nilled field must still have a simple type" do
    rules = ~s(<xs:unique name="u"><xs:selector xpath="row"/><xs:field xpath="."/></xs:unique>)
    members = ~s(<xs:element name="row" nillable="true" maxOccurs="unbounded"/>)
    schema = compile!(source(rules, members))
    open = ~s(<r xmlns:i="#{@xs}-instance" xmlns:x="#{@xs}">)
    nilled = ~s(<row i:type="x:string" i:nil="true"/>)
    assert :ok = Formata.validate("#{open}#{nilled}</r>", schema)
    error(~s(#{open}#{nilled}<row i:nil="true"/></r>), schema, :invalid_identity_field)
  end

  test "identity constraints are checked eagerly, including unused elements" do
    ref =
      ~s(<xs:keyref name="ref" refer="rows"><xs:selector xpath="v"/><xs:field xpath="."/></xs:keyref>)

    for {rules, code} <- [
          {~s(<xs:key name="k"/>), :invalid_identity_constraint},
          {~s(<xs:key name="k"><xs:field xpath="."/></xs:key>), :invalid_identity_constraint},
          {~s(<xs:key name="k"><xs:selector xpath="."/></xs:key>), :invalid_identity_constraint},
          {@key <> @key, :duplicate_declaration},
          {ref, :unresolved_reference},
          {ref <> @key, :invalid_identity_constraint},
          {String.replace(ref, ~s(refer="rows"), ~s(refer="ref")), :invalid_identity_constraint}
        ] do
      assert {:error, [%Error{kind: :schema, code: ^code, schema_path: [_ | _]}]} =
               Schema.xml_schema(source(rules))
    end
  end

  test "selector and field expressions accept only the XSD 1.0 XPath subset" do
    for {selector, field} <- [
          {"", "."},
          {"/r", "."},
          {"//row", "."},
          {"row |", "."},
          {"row//sub", "."},
          {"row[1]", "."},
          {"@id", "."},
          {"@*", "."},
          {"attribute::id", "."},
          {"row", "@id/n"},
          {"row", "parent::id"},
          {"row", "text()"},
          {"row", "notBound:id"},
          {"row", "notBound:*"},
          {"row", "@a:b:c"},
          {"row", "*:id"},
          {"row", ". / /value"}
        ] do
      rule =
        ~s(<xs:key name="k"><xs:selector xpath="#{selector}"/><xs:field xpath="#{field}"/></xs:key>)

      assert {:error,
              [%Error{kind: :schema, code: :invalid_identity_xpath, schema_path: [_ | _]}]} =
               Schema.xml_schema(source(rule))
    end
  end

  test "selector work and compiled paths are bounded independently" do
    expression = String.duplicate("x/", 2049) <> "y"
    oversized = String.replace(@key, ~s(xpath="row"), ~s(xpath="#{expression}"))
    assert {:error, [%Error{code: :limit_exceeded}]} = Schema.xml_schema(source(oversized))

    paths = Enum.map_join(1..120, " | ", &"v#{&1}")
    many = source(String.replace(@key, ~s(xpath="row"), ~s(xpath="#{paths}")))

    assert {:error, [%Error{code: :limit_exceeded}]} =
             Schema.xml_schema(many, max_components: 100)

    schema = compile!(many)

    assert {:error, [%Error{code: :limit_exceeded, details: %{limit: :max_operations}}]} =
             Formata.validate("<r><row/></r>", schema, max_operations: 100)

    assert :ok = Formata.validate("<r><row/></r>", schema)
  end
end
