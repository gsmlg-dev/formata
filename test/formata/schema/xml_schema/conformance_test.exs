defmodule Formata.Schema.XMLSchema.ConformanceTest do
  use ExUnit.Case, async: true

  alias Formata.{Error, Schema}

  # Checked independently with libxml2 2.14.6 (lxml 6.1.1) and JDK 21 JAXP.
  # The fixtures are self-contained and exercise the public API without Python.
  @s3 "http://s3.amazonaws.com/doc/2006-03-01/"
  @xsi "http://www.w3.org/2001/XMLSchema-instance"

  test "a simplified S3 listing uses namespace identity, ordered entries and typed sizes" do
    schema = """
    <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema"
               targetNamespace="#{@s3}" xmlns:s="#{@s3}" elementFormDefault="qualified">
      <xs:element name="ListBucketResult">
        <xs:complexType>
          <xs:sequence>
            <xs:element name="Name" type="xs:string"/>
            <xs:element name="Contents" type="s:Entry" minOccurs="0" maxOccurs="unbounded"/>
            <xs:element name="IsTruncated" type="xs:boolean"/>
          </xs:sequence>
        </xs:complexType>
      </xs:element>
      <xs:complexType name="Entry">
        <xs:sequence>
          <xs:element name="Key" type="xs:string"/>
          <xs:element name="Size" type="xs:nonNegativeInteger"/>
        </xs:sequence>
      </xs:complexType>
    </xs:schema>
    """

    list = fn entries ->
      ~s(<ListBucketResult xmlns="#{@s3}"><Name>docs</Name>#{entries}) <>
        "<IsTruncated>false</IsTruncated></ListBucketResult>"
    end

    item = "<Contents><Key>雪&amp;ice</Key><Size>0012</Size></Contents>"

    check(schema,
      valid: [
        list.(""),
        list.(item <> item),
        ~s(<x:ListBucketResult xmlns:x="#{@s3}"><x:Name/><x:IsTruncated>0</x:IsTruncated></x:ListBucketResult>)
      ],
      invalid: [
        list.(String.replace(item, "0012", "-1")),
        list.(~s(<Contents xmlns=""><Key/><Size>0</Size></Contents>)),
        list.("<Contents><Size>0</Size><Key/></Contents>"),
        list.("") |> String.replace("false", "False")
      ]
    )
  end

  test "a repeating choice may contain a sequence and a trailing optional element" do
    schema = """
    <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">
      <xs:element name="r">
        <xs:complexType>
          <xs:sequence>
            <xs:choice minOccurs="1" maxOccurs="2">
              <xs:element name="a" type="xs:string"/>
              <xs:sequence>
                <xs:element name="b" type="xs:string"/>
                <xs:element name="c" type="xs:string"/>
              </xs:sequence>
            </xs:choice>
            <xs:element name="d" minOccurs="0" type="xs:string"/>
          </xs:sequence>
        </xs:complexType>
      </xs:element>
    </xs:schema>
    """

    check(schema,
      valid: ["<r><a/></r>", "<r><b/><c/><!--x--><a/><d/></r>", "<r><b/><c/><b/><c/></r>"],
      invalid: ["<r/>", "<r><d/></r>", "<r><a/><b/></r>", "<r><a/><a/><a/></r>", "<r>x<a/></r>"]
    )
  end

  test "a repeating nullable particle can consume zero through its maximum number of children" do
    schema = """
    <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">
      <xs:element name="r">
        <xs:complexType>
          <xs:sequence minOccurs="2" maxOccurs="3">
            <xs:element name="a" type="xs:string" minOccurs="0"/>
            <xs:element name="b" type="xs:string" minOccurs="0"/>
          </xs:sequence>
        </xs:complexType>
      </xs:element>
    </xs:schema>
    """

    check(schema,
      valid: ["<r/>", "<r><a/></r>", "<r><b/><a/><b/><a/><b/></r>"],
      invalid: ["<r><b/><b/><b/><a/></r>", "<r><a/><a/><a/><a/></r>"]
    )
  end

  test "two runs of one to three children can split a run of two through six" do
    schema = """
    <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">
      <xs:element name="r">
        <xs:complexType>
          <xs:sequence minOccurs="2" maxOccurs="2">
            <xs:element name="a" type="xs:string" maxOccurs="3"/>
          </xs:sequence>
        </xs:complexType>
      </xs:element>
    </xs:schema>
    """

    doc = fn count -> "<r>" <> String.duplicate("<a/>", count) <> "</r>" end
    check(schema, valid: Enum.map(2..6, doc), invalid: Enum.map([0, 1, 7], doc))
  end

  test "a zero-count branch does not make a required choice nullable" do
    schema = """
    <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">
      <xs:element name="r">
        <xs:complexType>
          <xs:choice minOccurs="2" maxOccurs="2">
            <xs:sequence minOccurs="0" maxOccurs="0"><xs:element name="gone"/></xs:sequence>
            <xs:element name="a" type="xs:int" maxOccurs="3"/>
            <xs:element name="b" type="xs:string"/>
          </xs:choice>
        </xs:complexType>
      </xs:element>
    </xs:schema>
    """

    check(schema,
      valid: ["<r><a>1</a><a>2</a></r>", "<r><b/><a>1</a><a>2</a></r>"],
      invalid: ["<r/>", "<r><b/></r>", "<r><gone/><b/></r>", "<r><a>1</a><a>x</a></r>"]
    )
  end

  test "all accepts permutations and applies required, fixed and nillable independently" do
    schema = """
    <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">
      <xs:element name="r">
        <xs:complexType>
          <xs:all>
            <xs:element name="n" type="xs:int" nillable="true"/>
            <xs:element name="v" type="xs:int" minOccurs="0" fixed="1"/>
          </xs:all>
          <xs:attribute name="id" type="xs:positiveInteger" use="required"/>
        </xs:complexType>
      </xs:element>
    </xs:schema>
    """

    check(schema,
      valid: [
        ~s(<r id="1"><n>0</n></r>),
        ~s(<r id="2"><v>1</v><n xmlns:xsi="#{@xsi}" xsi:nil="true"/></r>),
        ~s(<r id="3"><n>-1</n><v/></r>)
      ],
      invalid: [
        "<r><n>1</n></r>",
        ~s(<r id="1"><v/></r>),
        ~s(<r id="1"><n>1</n><n>2</n></r>),
        ~s(<r id="1"><n>1</n><v>2</v></r>),
        ~s(<r id="1"><n xmlns:xsi="#{@xsi}" xsi:nil="1"> </n></r>)
      ]
    )
  end

  test "mixed content, nested global element references and a restricted attribute" do
    schema = """
    <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">
      <xs:element name="p">
        <xs:complexType mixed="true">
          <xs:sequence>
            <xs:element ref="p" minOccurs="0" maxOccurs="unbounded"/>
          </xs:sequence>
          <xs:attribute name="lang" default="zh">
            <xs:simpleType>
              <xs:restriction base="xs:token">
                <xs:enumeration value="zh"/>
                <xs:enumeration value="en"/>
              </xs:restriction>
            </xs:simpleType>
          </xs:attribute>
        </xs:complexType>
      </xs:element>
    </xs:schema>
    """

    check(schema,
      valid: ["<p/>", ~s(<p lang=" en ">a<p>雪<p/></p><![CDATA[<]]><p/>b</p>)],
      invalid: ["<p><x/></p>", ~s(<p><p lang="x"/></p>), ~s(<p extra="1"/>)]
    )
  end

  test "derived types retain base content and distinguish qualified attributes" do
    schema = """
    <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema" xmlns:m="urn:m"
               targetNamespace="urn:m" attributeFormDefault="qualified">
      <xs:complexType name="Amount">
        <xs:simpleContent>
          <xs:extension base="xs:decimal">
            <xs:attribute name="unit" type="xs:string" use="required"/>
          </xs:extension>
        </xs:simpleContent>
      </xs:complexType>
      <xs:complexType name="Base">
        <xs:sequence><xs:element name="id" type="xs:int"/></xs:sequence>
      </xs:complexType>
      <xs:element name="order">
        <xs:complexType>
          <xs:complexContent>
            <xs:extension base="m:Base">
              <xs:sequence><xs:element name="cost" type="m:Amount"/></xs:sequence>
            </xs:extension>
          </xs:complexContent>
        </xs:complexType>
      </xs:element>
    </xs:schema>
    """

    order = ~s(<o:order xmlns:o="urn:m"><id>7</id><cost o:unit="USD">1.20</cost></o:order>)

    check(schema,
      valid: [order],
      invalid: [
        String.replace(order, "o:unit", "unit"),
        String.replace(order, "<id>7</id>", ""),
        String.replace(order, "1.20", "1e3")
      ]
    )
  end

  test "nested repetitions share the operation budget and retain distinct following positions" do
    schema = """
    <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">
      <xs:element name="r">
        <xs:complexType>
          <xs:sequence>
            <xs:sequence minOccurs="2" maxOccurs="2">
              <xs:element name="a" maxOccurs="2"/>
            </xs:sequence>
            <xs:element name="b"/>
          </xs:sequence>
        </xs:complexType>
      </xs:element>
    </xs:schema>
    """

    assert {:ok, compiled} = Schema.xml_schema(schema)
    xml = "<r><a/><a/><b/></r>"

    assert {:error, [%Error{code: :limit_exceeded, details: %{limit: :max_operations}}]} =
             Formata.validate(xml, compiled, max_operations: 12)

    assert :ok = Formata.validate(xml, compiled)

    ambiguous = String.replace(schema, ~s(name="b"), ~s(name="a"))
    assert {:error, [%Error{code: :ambiguous_content}]} = Schema.xml_schema(ambiguous)
  end

  test "XSD 1.0 unions with an anySimpleType fallback retain typed fixed values" do
    xsd = """
    <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">
      <xs:simpleType name="Either">
        <xs:union memberTypes="xs:int xs:anySimpleType"/>
      </xs:simpleType>
      <xs:element name="number" type="Either" fixed="1"/>
      <xs:element name="text" type="Either" fixed="a b"/>
    </xs:schema>
    """

    check(xsd,
      valid: ["<number>+01</number>", "<text>a b</text>"],
      invalid: ["<number>1.0</number>", "<text>a  b</text>", "<text>a</text>"]
    )

    invalid =
      String.replace(xsd, "</xs:schema>", """
        <xs:simpleType name="Items"><xs:list itemType="Either"/></xs:simpleType>
      </xs:schema>
      """)

    assert {:error, [%Error{code: :invalid_type}]} = Schema.xml_schema(invalid)
  end

  defp check(xsd, cases) do
    assert {:ok, schema} = Schema.xml_schema(xsd)

    for xml <- cases[:valid] do
      assert :ok = Formata.validate(xml, schema), "expected valid XML #{xml}"
    end

    for xml <- cases[:invalid] do
      assert {:error, [%Error{kind: :validation} | _]} = Formata.validate(xml, schema),
             "expected a validation error for #{xml}"
    end
  end
end
