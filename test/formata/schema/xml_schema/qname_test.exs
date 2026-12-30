defmodule Formata.Schema.XMLSchema.QNameTest do
  use ExUnit.Case, async: true

  alias Formata.{Schema, XML}

  @xs "http://www.w3.org/2001/XMLSchema"
  @xsi "http://www.w3.org/2001/XMLSchema-instance"

  defp xsd(body, attrs \\ ""), do: ~s(<xs:schema xmlns:xs="#{@xs}" #{attrs}>#{body}</xs:schema>)

  defp compile!(body, attrs \\ "", opts \\ []) do
    assert {:ok, schema} = Schema.xml_schema(xsd(body, attrs), opts)
    schema
  end

  defp invalid(schema, xml) do
    assert {:error, [%{kind: :validation} = err]} = Formata.validate(xml, schema)
    err
  end

  defp schema_error(body) do
    assert {:error, [%{kind: :schema} = err]} = Schema.xml_schema(xsd(body))
    err
  end

  test "qualified values resolve in the local instance scope after whitespace collapse" do
    schema = compile!(~s(<xs:element name="n" type="xs:QName"/>))

    for value <- ["item", "xml:lang", " p:雪 ", "&#9;p:item&#10;", "p:ab-12"] do
      assert :ok = Formata.validate(~s(<n xmlns:p="urn:data">#{value}</n>), schema)
    end

    for value <- [
          "",
          " ",
          "lost:x",
          "xmlns:lang",
          "p:",
          ":x",
          "p:9",
          "p:a:b",
          "1name",
          "a b",
          "p :x",
          "p:🙂"
        ] do
      invalid(schema, ~s(<n xmlns:p="urn:data">#{value}</n>))
    end
  end

  test "each enumeration has its own bindings and QName values need no import" do
    schema =
      compile!("""
      <xs:element name="n" type="Tag"/>
      <xs:simpleType name="Tag"><xs:restriction base="xs:QName">
        <xs:enumeration xmlns:p="urn:a" value=" p:item "/>
        <xs:enumeration xmlns:p="urn:b" value="p:other"/>
        <xs:enumeration xmlns="urn:c" value="third"/>
        <xs:enumeration value="plain"/>
      </xs:restriction></xs:simpleType>
      """)

    for {ns, v} <- [{"urn:a", "item"}, {"urn:b", "other"}, {"urn:c", "third"}] do
      xml = ~s(<n xmlns:x="#{ns}">x:#{v}</n>)
      assert {:ok, doc} = XML.decode(xml)
      assert :ok = Formata.validate(doc, schema)
      assert :ok = Formata.validate(doc.root, schema)
      assert :enumeration == invalid(schema, ~s(<n xmlns:p="urn:other">p:#{v}</n>)).code
    end

    assert :ok = Formata.validate("<n>plain</n>", schema)
    invalid(schema, "<n>third</n>")
    invalid(schema, ~s(<n xmlns:p="urn:a">p:other</n>))
  end

  test "nonempty content and attributes compare against the expanded schema fixed value" do
    schema =
      compile!("""
      <xs:element name="n" type="xs:QName" fixed="s:q" xmlns:s="urn:s"/>
      <xs:element name="r"><xs:complexType>
        <xs:attribute name="kind" type="xs:QName" fixed="s:q" xmlns:s="urn:s"/>
      </xs:complexType></xs:element>
      """)

    assert :ok = Formata.validate(~s(<n xmlns:s="urn:other"/>), schema)
    assert :ok = Formata.validate(~s(<n xmlns:q="urn:s">q:q</n>), schema)
    assert :ok = Formata.validate(~s(<r xmlns:q="urn:s" kind="q:q"/>), schema)
    assert :fixed == invalid(schema, ~s(<n xmlns:s="urn:other">s:q</n>)).code
    assert :fixed == invalid(schema, ~s(<r xmlns:s="urn:other" kind="s:q"/>)).code
    schema_error(~s(<xs:element name="n" type="xs:QName" default="missing:x"/>))
    schema_error(~s(<xs:attribute name="n" type="xs:QName" fixed="missing:x"/>))
  end

  test "empty elements assess the default lexical value in the instance scope" do
    for kind <- ["fixed", "default"] do
      schema =
        compile!("""
        <xs:element name="n" type="Tag" #{kind}="p:x" xmlns:p="urn:a"/>
        <xs:simpleType name="Tag">
          <xs:restriction base="xs:QName"><xs:enumeration xmlns:s="urn:a" value="s:x"/></xs:restriction>
        </xs:simpleType>
        """)

      assert :ok = Formata.validate(~s(<n xmlns:p="urn:a"/>), schema)
      assert :ok = Formata.validate(~s(<n xmlns:q="urn:a">q:x</n>), schema)
      invalid(schema, "<n/>")
      invalid(schema, ~s(<n xmlns:p="urn:b"/>))
    end
  end

  test "attribute references compare and inherit fixed values by expanded name" do
    body = """
    <xs:attribute name="a" xmlns:t="urn:one" type="xs:QName" fixed="t:x"/>
    <xs:element name="r"><xs:complexType>
      <xs:attribute ref="a" xmlns:p="urn:one" fixed="p:x"/>
    </xs:complexType></xs:element>
    """

    for source <- [body, String.replace(body, ~s( fixed="p:x"), "")] do
      schema = compile!(source)
      assert :ok = Formata.validate(~s(<r a="v:x" xmlns:v="urn:one"/>), schema)
      invalid(schema, ~s(<r a="t:x" xmlns:t="urn:two"/>))
    end

    schema_error(String.replace(body, ~s(xmlns:p="urn:one"), ~s(xmlns:p="urn:two")))
  end

  test "unprefixed QName attribute values use the instance default namespace" do
    schema =
      compile!(
        """
        <xs:element name="r"><xs:complexType>
          <xs:attribute name="kind" type="xs:QName" fixed="s:q" xmlns:s="urn:s"/>
        </xs:complexType></xs:element>
        """,
        ~s(targetNamespace="urn:s")
      )

    assert :ok = Formata.validate(~s(<r xmlns="urn:s" kind="q"/>), schema)
    invalid(schema, ~s(<p:r xmlns:p="urn:s" kind="q"/>))
  end

  test "lists and unions preserve lexical namespace scope, order and item count" do
    schema =
      compile!("""
      <xs:simpleType name="Value"><xs:union memberTypes="xs:int xs:QName"/></xs:simpleType>
      <xs:simpleType name="Values"><xs:list itemType="Value"/></xs:simpleType>
      <xs:simpleType name="Pair"><xs:restriction base="Values">
        <xs:length value="2"/>
        <xs:enumeration xmlns:q="urn:s" value="q:x 1"/>
      </xs:restriction></xs:simpleType>
      <xs:element name="r" type="Pair"/>
      """)

    assert :ok = Formata.validate(~s(<r xmlns:d="urn:s"> d:x &#9; 001 </r>), schema)
    invalid(schema, ~s(<r xmlns:d="urn:s">1 d:x</r>))
    invalid(schema, "<r>d:x 1</r>")
    invalid(schema, ~s(<r xmlns:d="urn:s">d:x 1 d:x</r>))
  end

  test "QName patterns check lexical names while deprecated length facets always accept values" do
    schema =
      compile!("""
      <xs:element name="n"><xs:simpleType><xs:restriction base="xs:QName">
        <xs:length value="100"/>
        <xs:pattern value="p:.*"/>
        <xs:enumeration xmlns:p="urn:s" value="p:q"/>
      </xs:restriction></xs:simpleType></xs:element>
      """)

    assert :ok = Formata.validate(~s(<n xmlns:p="urn:s">p:q</n>), schema)
    assert :pattern == invalid(schema, ~s(<n xmlns:v="urn:s">v:q</n>)).code

    for facet <- [
          ~s(<xs:length value="-1"/>),
          ~s(<xs:whiteSpace value="replace"/>),
          ~s(<xs:totalDigits value="3"/>),
          ~s(<xs:enumeration value="missing:q"/>)
        ] do
      schema_error(
        ~s(<xs:simpleType name="T"><xs:restriction base="xs:QName">#{facet}</xs:restriction></xs:simpleType>)
      )
    end
  end

  test "identity fields compare expanded QName values including schema defaults and xsi:type" do
    schema =
      compile!("""
      <xs:element name="r">
        <xs:complexType><xs:sequence>
          <xs:element name="row" maxOccurs="unbounded"><xs:complexType>
            <xs:attribute name="name" type="xs:QName" default="d:x" xmlns:d="urn:s"/>
          </xs:complexType></xs:element>
          <xs:element name="typed" minOccurs="0"/>
        </xs:sequence></xs:complexType>
        <xs:key name="k"><xs:selector xpath="row"/><xs:field xpath="@name"/></xs:key>
        <xs:keyref name="ref" refer="k">
          <xs:selector xpath="typed"/><xs:field xpath="@xsi:type" xmlns:xsi="#{@xsi}"/>
        </xs:keyref>
      </xs:element>
      """)

    duplicate = ~s(<r xmlns:t="urn:s"><row/><row name="t:x"/></r>)
    assert :duplicate_key == invalid(schema, duplicate).code

    assert :ok =
             Formata.validate(
               ~s(<r><row xmlns:t="urn:a" name="t:x"/><row xmlns:t="urn:b" name="t:x"/></r>),
               schema
             )

    assert :ok =
             Formata.validate(
               ~s(<r xmlns:a="#{@xs}" xmlns:b="#{@xs}" xmlns:xsi="#{@xsi}"><row name="a:int"/><typed xsi:type="b:int">1</typed></r>),
               schema
             )
  end
end
