defmodule Formata.Schema.XMLSchema.QNameNotationTest do
  use ExUnit.Case, async: true

  alias Formata.Schema

  @xs "http://www.w3.org/2001/XMLSchema"
  @xsi "http://www.w3.org/2001/XMLSchema-instance"
  @png ~s(<xs:notation name="png" public="image/png"/>)
  @root ~s(<xs:element name="n" type="Img"/>)

  defp xsd(body, attrs \\ ""), do: ~s(<xs:schema xmlns:xs="#{@xs}" #{attrs}>#{body}</xs:schema>)

  defp compile!(body, opts \\ []) do
    assert {:ok, schema} = Schema.xml_schema(xsd(body), opts)
    schema
  end

  defp errored(body) do
    assert {:error, [%{kind: :schema} = error]} = Schema.xml_schema(xsd(body))
    error
  end

  defp image(value, base \\ "xs:NOTATION") do
    """
    <xs:simpleType name="Img"><xs:restriction base="#{base}">
      <xs:enumeration value="#{value}"/>
    </xs:restriction></xs:simpleType>
    """
  end

  test "declarations require a valid name and identifiers, and system URIs never trigger resolution" do
    resolver = fn request ->
      send(self(), request)
      {:error, :unexpected}
    end

    compile!(
      """
      <xs:notation name="n" public="image/png"/>
      <xs:notation name="m" system="https://example.invalid/image"/>
      <xs:notation name="img" public="" system="viewer.exe"><xs:annotation/></xs:notation>
      <xs:element name="m" type="xs:token"/>
      """,
      resolver: resolver
    )

    refute_received _

    for body <- [
          @png <> @png,
          ~s(<xs:notation name="n"/>),
          ~s(<xs:notation public="mime"/>),
          ~s(<xs:notation name="x:n" public="mime"/>),
          ~s(<xs:notation name="n" system="%ZZ"/>),
          ~s(<xs:notation name="n" public="x">data</xs:notation>),
          ~s(<xs:notation name="n" public="x"><xs:attribute name="nested"/></xs:notation>)
        ],
        do: errored(body)
  end

  test "direct NOTATION use requires an enumeration including via xsi:type" do
    for body <- [
          ~s(<xs:element name="n" type="xs:NOTATION"/>),
          ~s(<xs:attribute name="x" type="xs:NOTATION"/>),
          ~s(<xs:element name="n"><xs:simpleType><xs:restriction base="xs:NOTATION"/></xs:simpleType></xs:element>),
          ~s(<xs:simpleType name="Img"><xs:restriction base="xs:NOTATION"><xs:pattern value="png"/></xs:restriction></xs:simpleType>) <>
            @root
        ],
        do: errored(@png <> body)

    schema = compile!(@png <> ~s(<xs:element name="n"/>))

    assert {:error, [%{kind: :validation}]} =
             Formata.validate(
               ~s(<n xmlns:xsi="#{@xsi}" xmlns:xs="#{@xs}" xsi:type="xs:NOTATION">png</n>),
               schema
             )
  end

  test "only enumerated notations are valid and each enumeration must be declared" do
    both = """
    <xs:simpleType name="Both"><xs:restriction base="xs:NOTATION">
      <xs:enumeration value=" png "/>
      <xs:enumeration value="jpg"/>
    </xs:restriction></xs:simpleType>
    """

    declarations = @png <> ~s(<xs:notation name="jpg" system="jpeg"/>)
    schema = compile!(@root <> image("png", "Both") <> both <> declarations)
    assert :ok = Formata.validate("<n> png </n>", schema)

    for data <- ["jpg", "gif", "z:png"] do
      assert {:error, [%{kind: :validation}]} = Formata.validate("<n>#{data}</n>", schema)
    end

    assert :unresolved_reference == errored(@png <> image("jpg")).code
    errored(@png <> image("img:png"))
    errored(declarations <> both <> image("gif", "Both"))
  end

  test "imported notations resolve by target namespace and compare expanded names" do
    imported = xsd(@png, ~s(targetNamespace="urn:formats"))

    body = """
    <xs:import namespace="urn:formats" schemaLocation="formats.xsd"/>
    <xs:element name="r"><xs:complexType>
      <xs:attribute name="format" type="Img" use="required"/>
    </xs:complexType></xs:element>
    <xs:simpleType name="Img"><xs:restriction base="xs:NOTATION">
      <xs:enumeration xmlns:o="urn:formats" value="o:png"/>
    </xs:restriction></xs:simpleType>
    """

    schema = compile!(body, resolver: fn %{uri: "formats.xsd"} -> {:ok, imported} end)
    assert :ok = Formata.validate(~s(<r xmlns:p="urn:formats" format="p:png"/>), schema)

    for xml <- [~s(<r format="png"/>), ~s(<r xmlns:o="urn:wrong" format="o:png"/>)],
        do: assert({:error, [%{kind: :validation}]} = Formata.validate(xml, schema))
  end

  test "chameleon includes adopt the notation reference with its declaration" do
    shared = xsd(@png <> image("png") <> @root)
    main = xsd(~s(<xs:include schemaLocation="image.xsd"/>), ~s(targetNamespace="urn:img"))

    assert {:ok, schema} =
             Schema.xml_schema(main, resolver: fn %{uri: "image.xsd"} -> {:ok, shared} end)

    assert :ok = Formata.validate(~s(<n xmlns="urn:img">png</n>), schema)

    assert {:error, [%{kind: :validation}]} =
             Formata.validate(~s(<i:n xmlns:i="urn:img">png</i:n>), schema)
  end

  test "notation members in lists and unions check declarations when selected" do
    body = """
    <xs:simpleType name="IdOrImg"><xs:union memberTypes="xs:int xs:NOTATION"/></xs:simpleType>
    <xs:simpleType name="Images"><xs:list itemType="xs:NOTATION"/></xs:simpleType>
    <xs:element name="i" type="IdOrImg"/>
    <xs:element name="all" type="Images"/>
    """

    schema = compile!(body <> @png)

    for xml <- ["<i>1</i>", "<i>png</i>", "<all>png png</all>"],
        do: assert(:ok = Formata.validate(xml, schema))

    for xml <- ["<i>gif</i>", "<all>png jpg</all>"],
        do: assert({:error, [%{kind: :validation}]} = Formata.validate(xml, schema))

    errored(body <> @png <> image("gif", "IdOrImg"))
    errored(body <> @png <> image("png gif", "Images"))
  end
end
