defmodule Formata.Schema.XMLSchema.SubstitutionTest do
  use ExUnit.Case, async: true

  alias Formata.Schema

  @xs "http://www.w3.org/2001/XMLSchema"
  @xsi "http://www.w3.org/2001/XMLSchema-instance"
  @head ~s(<xs:element name="head" abstract="true" type="xs:integer"/>)
  @member ~s(<xs:element name="n" type="xs:positiveInteger" substitutionGroup="head"/>)
  @ref ~s(<xs:element ref="head"/>)
  @root """
  <xs:element name="root"><xs:complexType>
    <xs:sequence><xs:element ref="head" maxOccurs="3"/></xs:sequence>
  </xs:complexType></xs:element>
  """

  defp schema(body, attrs \\ ""),
    do: ~s(<xs:schema xmlns:xs="#{@xs}" #{attrs}>#{body}</xs:schema>)

  defp compile!(body) do
    assert {:ok, result} = Schema.xml_schema(schema(body))
    result
  end

  defp owner(model),
    do: ~s(<xs:element name="root"><xs:complexType>#{model}</xs:complexType></xs:element>)

  test "forward affiliations are transitive and each occurrence uses the actual declaration" do
    last = ~s(<xs:element name="last" substitutionGroup="n" fixed="7"/>)
    s = compile!(@root <> last <> @member <> @head)
    assert :ok = Formata.validate("<root><n>9</n><last>007</last></root>", s)
    assert :ok = Formata.validate("<last>7</last>", s)
    assert {:error, [%{code: :fixed}]} = Formata.validate("<root><last>3</last></root>", s)

    assert {:error, [%{code: :abstract_element}]} =
             Formata.validate("<root><head>3</head></root>", s)

    assert {:error, [%{code: :abstract_element}]} = Formata.validate("<head>3</head>", s)
    assert {:error, _} = Formata.validate("<root><n>0</n></root>", s)

    assert {:error, _} =
             Formata.validate("<root><n>1</n><last>7</last><n>2</n><n>3</n></root>", s)
  end

  test "omitting a member type inherits a head's anonymous type but not its nillability" do
    body = """
    <xs:element name="head" nillable="true">
      <xs:simpleType><xs:restriction base="xs:integer"><xs:minInclusive value="10"/></xs:restriction></xs:simpleType>
    </xs:element>
    <xs:element name="n" substitutionGroup="head"/>
    """

    s = compile!(@root <> body)
    assert :ok = Formata.validate("<root><n>10</n></root>", s)

    assert {:error, [%{code: :not_nillable}]} =
             Formata.validate(~s(<n xmlns:xsi="#{@xsi}" xsi:nil="true"/>), s)

    assert {:error, _} = Formata.validate("<root><n>9</n></root>", s)
  end

  test "a head and all its substitutes share one xs:all slot" do
    model = ~s(<xs:all>#{@ref}<xs:element name="tail"/></xs:all>)
    s = compile!(owner(model) <> String.replace(@head, ~s(abstract="true"), "") <> @member)

    for body <- ["<tail/><n>1</n>", "<head>1</head><tail/>", "<n>2</n><tail/>"] do
      assert :ok = Formata.validate("<root>#{body}</root>", s)
    end

    for body <- ["<n>1</n><head>2</head><tail/>", "<n>1</n><tail/><n>1</n>", "<tail/>"] do
      assert {:error, _} = Formata.validate("<root>#{body}</root>", s)
    end
  end

  test "reference names include expanded names from imported schemas" do
    external =
      schema(
        ~s(<xs:element name="head" type="xs:int" abstract="true"/>),
        ~s(targetNamespace="urn:other")
      )

    main =
      schema(
        """
        <xs:import namespace="urn:other" schemaLocation="other"/>
        <xs:element name="n" type="xs:byte" substitutionGroup="o:head"/>
        <xs:element name="root"><xs:complexType>
          <xs:choice><xs:element ref="o:head"/><xs:element name="n" type="xs:boolean"/></xs:choice>
        </xs:complexType></xs:element>
        """,
        ~s(targetNamespace="urn:main" xmlns:o="urn:other")
      )

    assert {:ok, s} =
             Schema.xml_schema(main,
               resolver: fn %{kind: :import, uri: "other"} -> {:ok, external} end
             )

    assert :ok = Formata.validate(~s(<r:root xmlns:r="urn:main"><r:n>127</r:n></r:root>), s)
    assert :ok = Formata.validate(~s(<r:root xmlns:r="urn:main"><n>true</n></r:root>), s)

    assert {:error, _} =
             Formata.validate(~s(<r:root xmlns:r="urn:main"><r:n>true</r:n></r:root>), s)
  end

  test "substitutionGroup is global and affiliations must exist and be acyclic" do
    for {body, code} <- [
          {@member, :unresolved_reference},
          {~s(<xs:element name="head" substitutionGroup="head"/>), :reference_cycle},
          {@member <> ~s(<xs:element name="head" substitutionGroup="n"/>), :reference_cycle},
          {@head <> owner("<xs:sequence>#{@member}</xs:sequence>"), :invalid_schema},
          {@head <> String.replace(@member, "xs:positiveInteger", "xs:boolean"),
           :invalid_derivation},
          {@head <> String.replace(@member, "head", "unbound:head"), :invalid_qname}
        ] do
      assert {:error, [%{kind: :schema, code: ^code}]} = Schema.xml_schema(schema(body))
    end
  end

  test "final controls affiliation and block only controls substitution at a reference" do
    for method <- ["substitution", "restriction", "#all"] do
      s =
        compile!(
          @root <> String.replace(@head, ~s(abstract="true"), ~s(block="#{method}")) <> @member
        )

      assert :ok = Formata.validate("<n>1</n>", s)
      assert :ok = Formata.validate("<root><head>1</head></root>", s)
      assert {:error, _} = Formata.validate("<root><n>1</n></root>", s)
    end

    for method <- ["restriction", "#all"] do
      head = String.replace(@head, ~s(abstract="true"), ~s(final="#{method}"))
      assert {:error, [%{code: :invalid_derivation}]} = Schema.xml_schema(schema(head <> @member))

      assert {:ok, _} =
               Schema.xml_schema(
                 schema(head <> ~s(<xs:element name="same" substitutionGroup="head"/>))
               )
    end
  end

  test "blocks on intermediate complex types prevent transitive substitution" do
    body = """
    <xs:complexType name="Base"/>
    <xs:complexType name="Middle" block="extension">
      <xs:complexContent><xs:extension base="Base"/></xs:complexContent>
    </xs:complexType>
    <xs:complexType name="Child">
      <xs:complexContent><xs:extension base="Middle"><xs:attribute name="required" use="required"/></xs:extension></xs:complexContent>
    </xs:complexType>
    <xs:element name="head" type="Base"/>
    <xs:element name="middle" type="Middle" substitutionGroup="head"/>
    <xs:element name="n" type="Child" substitutionGroup="middle"/>
    """

    s = compile!(@root <> body)
    assert :ok = Formata.validate("<root><middle/></root>", s)
    assert :ok = Formata.validate(~s(<n required="yes"/>), s)
    assert {:error, _} = Formata.validate(~s(<root><n required="yes"/></root>), s)
    open = compile!(@root <> String.replace(body, ~s(block="extension"), ""))
    assert :ok = Formata.validate(~s(<root><n required="yes"/></root>), open)
    assert {:error, [%{code: :required}]} = Formata.validate("<root><n/></root>", open)
  end

  test "transitive names take part in ambiguity and declaration consistency checks" do
    last = ~s(<xs:element name="last" substitutionGroup="n"/>)

    for model <- [
          ~s(<xs:choice>#{@ref}<xs:element ref="last"/></xs:choice>),
          ~s(<xs:all>#{@ref}<xs:element ref="n"/></xs:all>),
          ~s(<xs:sequence><xs:element ref="head" minOccurs="0"/><xs:element ref="n"/></xs:sequence>)
        ] do
      assert {:error, [%{code: :ambiguous_content}]} =
               Schema.xml_schema(schema(owner(model) <> @head <> @member <> last))
    end

    model = ~s(<xs:sequence>#{@ref}<xs:element name="n" type="xs:boolean"/></xs:sequence>)

    assert {:error, [%{code: :inconsistent_declaration}]} =
             Schema.xml_schema(schema(owner(model) <> @head <> @member))
  end

  test "an allowed concrete member may narrow an abstract head in a restriction" do
    body = """
    <xs:complexType name="Base"><xs:sequence>#{@ref}</xs:sequence></xs:complexType>
    <xs:complexType name="Small"><xs:complexContent><xs:restriction base="Base">
      <xs:sequence><xs:element ref="n"/></xs:sequence>
    </xs:restriction></xs:complexContent></xs:complexType>
    <xs:element name="root" type="Small"/>
    """

    s = compile!(body <> @head <> @member)
    assert :ok = Formata.validate("<root><n>2</n></root>", s)
    blocked = String.replace(@head, ~s(abstract="true"), ~s(block="substitution"))

    assert {:error, [%{code: :invalid_derivation}]} =
             Schema.xml_schema(schema(body <> blocked <> @member))
  end

  test "derivation and component budgets bound transitive affiliation graphs in both directions" do
    members = for n <- 1..12, do: ~s(<xs:element name="x#{n}" substitutionGroup="x#{n - 1}"/>)
    elements = [~s(<xs:element name="x0"/>) | members]

    for nodes <- [elements, Enum.reverse(elements)] do
      source = schema(Enum.join(nodes))

      assert {:error, [%{code: :limit_exceeded, details: %{limit: :max_derivation_depth}}]} =
               Schema.xml_schema(source, max_derivation_depth: 11)

      assert {:ok, _} = Schema.xml_schema(source, max_derivation_depth: 12)

      assert {:error, [%{code: :limit_exceeded, details: %{limit: :max_components}}]} =
               Schema.xml_schema(source, max_components: 40)
    end
  end

  test "a union allows named members and their derived types unless restriction is blocked" do
    body = """
    <xs:simpleType name="Number"><xs:union memberTypes="xs:float xs:integer"/></xs:simpleType>
    <xs:element name="head" type="Number"/>
    <xs:element name="n" type="xs:short" substitutionGroup="head"/>
    """

    s = compile!(@root <> body)
    assert :ok = Formata.validate("<root><n>13</n></root>", s)
    xml = ~s(<head xmlns:xsi="#{@xsi}" xmlns:xs="#{@xs}" xsi:type="xs:integer">5</head>)
    assert :ok = Formata.validate(xml, s)

    blocked =
      compile!(
        @root <> String.replace(body, ~s(type="Number"), ~s(type="Number" block="restriction"))
      )

    assert {:error, [%{code: :invalid_xsi_type}]} = Formata.validate(xml, blocked)
    assert {:error, _} = Formata.validate("<root><n>13</n></root>", blocked)

    exact =
      body
      |> String.replace(~s(type="Number"), ~s(type="Number" block="restriction"))
      |> String.replace("xs:short", "xs:integer")

    assert :ok = Formata.validate("<root><n>13</n></root>", compile!(@root <> exact))
  end

  test "restriction compares concrete alternatives and keeps occurrence bounds on the group" do
    defs = @head <> @member <> ~s(<xs:element name="m" substitutionGroup="head"/>)

    restricted = fn particle ->
      schema(
        defs <>
          """
          <xs:complexType name="Base"><xs:sequence><xs:element ref="head" maxOccurs="3"/></xs:sequence></xs:complexType>
          <xs:complexType name="Derived"><xs:complexContent><xs:restriction base="Base">
            <xs:sequence>#{particle}</xs:sequence>
          </xs:restriction></xs:complexContent></xs:complexType>
          """
      )
    end

    choice = ~s(<xs:choice maxOccurs="2"><xs:element ref="m"/><xs:element ref="n"/></xs:choice>)
    assert {:ok, _} = Schema.xml_schema(restricted.(choice))

    assert {:error, [%{code: :invalid_derivation}]} =
             Schema.xml_schema(restricted.(~s(<xs:element ref="n" maxOccurs="2"/>)))
  end

  test "a sequence restricting xs:all can consume a substitution slot only once" do
    body = fn refs ->
      elements = Enum.map_join(refs, &~s(<xs:element ref="#{&1}"/>))

      schema("""
      <xs:element name="h"/><xs:element name="m" substitutionGroup="h"/><xs:element name="n"/>
      <xs:complexType name="Base"><xs:all>
        <xs:element ref="h"/><xs:element ref="n"/>
      </xs:all></xs:complexType>
      <xs:complexType name="Small"><xs:complexContent><xs:restriction base="Base">
        <xs:sequence>#{elements}</xs:sequence>
      </xs:restriction></xs:complexContent></xs:complexType>
      """)
    end

    for order <- [~w(m n), ~w(n m)] do
      assert {:ok, _} = Schema.xml_schema(body.(order))
    end

    assert {:error, [%{code: :invalid_derivation}]} = Schema.xml_schema(body.(~w(h m n)))
  end
end
