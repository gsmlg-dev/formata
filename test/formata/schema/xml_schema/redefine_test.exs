defmodule Formata.Schema.XMLSchema.RedefineTest do
  use ExUnit.Case, async: true

  alias Formata.{Schema, XML}

  @xs "http://www.w3.org/2001/XMLSchema"
  @xsi "http://www.w3.org/2001/XMLSchema-instance"
  @number ~s(<xs:simpleType name="N"><xs:restriction base="xs:positiveInteger"/></xs:simpleType>)
  @small ~s(<xs:simpleType name="N"><xs:restriction base="N"><xs:maxInclusive value="9"/></xs:restriction></xs:simpleType>)
  @group ~s(<xs:group name="g"><xs:sequence><xs:element name="a"/></xs:sequence></xs:group>)
  @attrs ~s(<xs:attributeGroup name="g"><xs:attribute name="code" type="xs:int" use="required"/></xs:attributeGroup>)
  @owner """
  <xs:element name="r"><xs:complexType>
    <xs:group ref="g"/>
    <xs:attributeGroup ref="g"/>
  </xs:complexType></xs:element>
  """

  defp schema(body, attrs \\ ""),
    do: ~s(<xs:schema xmlns:xs="#{@xs}" #{attrs}>#{body}</xs:schema>)

  defp redefine(body, file \\ "base.xsd"),
    do: ~s(<xs:redefine schemaLocation="#{file}">#{body}</xs:redefine>)

  defp compile(source, files, opts \\ []) do
    resolver = fn req ->
      send(self(), {:request, req})

      case Map.fetch(files, req.uri) do
        :error -> {:error, :absent}
        found -> found
      end
    end

    Schema.xml_schema(source, [resolver: resolver] ++ opts)
  end

  test "type restriction applies to uses in both documents, keeping both facets" do
    base = schema(@number <> ~s(<xs:element name="original" type="N"/>))
    root = schema(redefine(@small) <> ~s(<xs:element name="local" type="N"/>))
    assert {:ok, s} = compile(root, %{"types/base.xsd" => base}, base_uri: "types/root.xsd")

    assert_received {:request,
                     %{
                       kind: :redefine,
                       uri: "types/base.xsd",
                       location: "base.xsd",
                       base_uri: "types/root.xsd",
                       namespace: nil
                     }}

    for name <- ~w(original local) do
      assert :ok = Formata.validate("<#{name}>9</#{name}>", s)
      assert {:error, _} = Formata.validate("<#{name}>0</#{name}>", s)
      assert {:error, _} = Formata.validate("<#{name}>10</#{name}>", s)
    end

    refute_received {:request, _}
  end

  test "public recursion in a complex type sees the replacement, only its base sees the original" do
    base =
      schema("""
      <xs:complexType name="Tree"><xs:sequence>
        <xs:element name="child" type="Tree" minOccurs="0"/>
      </xs:sequence></xs:complexType>
      <xs:element name="root" type="Tree"/>
      """)

    ext = """
    <xs:complexType name="Tree"><xs:complexContent><xs:extension base="Tree">
      <xs:attribute name="label" use="required"/>
    </xs:extension></xs:complexContent></xs:complexType>
    """

    assert {:ok, s} = compile(schema(redefine(ext)), %{"base.xsd" => base})
    assert :ok = Formata.validate(~s(<root label="a"><child label="b"/></root>), s)

    assert {:error, [%{code: :required, path: [:children, 0]}]} =
             Formata.validate(~s(<root label="a"><child/></root>), s)

    assert {:error, [%{code: :invalid_xsi_type}]} =
             Formata.validate(~s(<root xmlns:xsi="#{@xsi}" xsi:type="Tree_redefined"/>), s)
  end

  test "chameleon adoption resolves QName bases using lexical scope and keeps independent versions" do
    body =
      ~s(<xs:simpleType name="N"><xs:restriction base="n:N"><xs:maxInclusive value="4"/></xs:restriction></xs:simpleType>)

    common = schema(@number <> ~s(<xs:element name="n" type="N"/>))
    assert {:ok, doc} = XML.decode(common)

    root =
      schema(
        ~s(<xs:import namespace="urn:b" schemaLocation="b.xsd"/>) <> redefine(body),
        ~s(targetNamespace="urn:a" xmlns:n="urn:a")
      )

    other = schema(~s(<xs:include schemaLocation="base.xsd"/>), ~s(targetNamespace="urn:b"))
    assert {:ok, result} = compile(root, %{"b.xsd" => other, "base.xsd" => doc.root})
    assert :ok = Formata.validate(~s(<n xmlns="urn:a">4</n>), result)
    assert {:error, _} = Formata.validate(~s(<n xmlns="urn:a">5</n>), result)
    assert :ok = Formata.validate(~s(<n xmlns="urn:b">5</n>), result)
    assert_received {:request, %{uri: "base.xsd"}}
    refute_received {:request, %{uri: "base.xsd"}}
  end

  test "chain through an included schema retains intermediate facets and respects limits" do
    base = schema(@number)
    middle = schema(redefine(@small))
    wrapper = schema(~s(<xs:include schemaLocation="middle.xsd"/>))

    top =
      ~s(<xs:simpleType name="N"><xs:restriction base="N"><xs:minInclusive value="5"/></xs:restriction></xs:simpleType>)

    source = schema(redefine(top, "wrapper.xsd") <> ~s(<xs:element name="n" type="N"/>))
    files = %{"base.xsd" => base, "middle.xsd" => middle, "wrapper.xsd" => wrapper}
    assert {:ok, result} = compile(source, files)
    assert :ok = Formata.validate("<n>6</n>", result)
    assert {:error, _} = Formata.validate("<n>4</n>", result)
    assert {:error, _} = Formata.validate("<n>10</n>", result)

    for {limit, max} <- [
          max_documents: 3,
          max_derivation_depth: 2,
          max_components: 2,
          max_bytes: byte_size(source) + 15
        ] do
      assert {:error, [%{code: :limit_exceeded, details: %{limit: ^limit}}]} =
               compile(source, files, [{limit, max}])
    end
  end

  test "group and attribute group with the same name can each reference their own base" do
    base = schema(@group <> @attrs <> @owner)

    replacements = """
    <xs:annotation/><xs:annotation/>
    <xs:group name="g"><xs:sequence>
      <xs:group ref="g" minOccurs="+01" maxOccurs="001"/>
      <xs:element name="b"/>
    </xs:sequence></xs:group>
    <xs:annotation/>
    <xs:attributeGroup name="g">
      <xs:attributeGroup ref="g"/>
      <xs:attribute name="extra" use="required"/>
    </xs:attributeGroup>
    """

    assert {:ok, s} = compile(schema(redefine(replacements)), %{"base.xsd" => base})
    assert :ok = Formata.validate(~s(<r code="1" extra="yes"><a/><b/></r>), s)
    assert {:error, [%{code: :required}]} = Formata.validate(~s(<r extra="yes"><a/><b/></r>), s)
    assert {:error, [%{code: :required}]} = Formata.validate(~s(<r code="1"><a/><b/></r>), s)

    assert {:error, [%{code: :missing_element}]} =
             Formata.validate(~s(<r code="1" extra="yes"><b/></r>), s)
  end

  test "implicit restrictions do not inherit optional uses, and dropping required attributes fails" do
    base =
      schema(
        @group <>
          String.replace(
            @attrs,
            "</xs:attributeGroup>",
            ~s(<xs:attribute name="old"/></xs:attributeGroup>)
          ) <> @owner
      )

    narrowed = String.replace(@attrs, "xs:int", "xs:byte")
    assert {:ok, s} = compile(schema(redefine(narrowed)), %{"base.xsd" => base})
    assert :ok = Formata.validate(~s(<r code="2"><a/></r>), s)
    assert {:error, _} = Formata.validate(~s(<r code="128"><a/></r>), s)

    assert {:error, [%{code: :unexpected_attribute}]} =
             Formata.validate(~s(<r code="2" old="x"><a/></r>), s)

    for invalid <- [
          ~s(<xs:attributeGroup name="g"/>),
          String.replace(@attrs, "xs:int", "xs:long"),
          String.replace(@group, ~s(name="a"), ~s(name="b"))
        ] do
      assert {:error, [%{kind: :schema}]} =
               compile(schema(redefine(invalid)), %{"base.xsd" => base})
    end
  end

  test "all restricting all follows declared particle order even though instances can reorder" do
    group = fn a, b ->
      ~s(<xs:group name="g"><xs:all><xs:element name="#{a}"/><xs:element name="#{b}"/></xs:all></xs:group>)
    end

    base = schema(group.("a", "b") <> @attrs <> @owner)
    assert {:ok, s} = compile(schema(redefine(group.("a", "b"))), %{"base.xsd" => base})
    assert :ok = Formata.validate(~s(<r code="1"><b/><a/></r>), s)

    assert {:error, [%{code: :invalid_derivation}]} =
             compile(schema(redefine(group.("b", "a"))), %{"base.xsd" => base})
  end

  test "reject wrong kinds, incorrect self-reference, duplicate replacement and misplaced directives" do
    files = %{"base.xsd" => schema(@group <> @attrs <> @number)}

    for change <- [
          @small <> @small,
          String.replace(@small, ~s(base="N"), ~s(base="xs:int")),
          ~s(<xs:complexType name="N"><xs:complexContent><xs:extension base="N"/></xs:complexContent></xs:complexType>),
          ~s(<xs:simpleType name="N"><xs:list itemType="N"/></xs:simpleType>),
          ~s(<xs:element name="r"/>),
          ~s(<xs:group name="g"><xs:choice><xs:group ref="g" minOccurs="0"/></xs:choice></xs:group>),
          ~s(<xs:group name="g"><xs:sequence><xs:group ref="g" maxOccurs="2"/></xs:sequence></xs:group>),
          ~s(<xs:group name="g"><xs:sequence><xs:group ref="g"/><xs:group ref="g"/></xs:sequence></xs:group>),
          ~s(<xs:attributeGroup name="g"><xs:attributeGroup ref="g"/><xs:attributeGroup ref="g"/></xs:attributeGroup>)
        ] do
      assert {:error, [%{kind: :schema}]} = compile(schema(redefine(change)), files)
    end

    assert {:error, [%{code: :invalid_schema}]} =
             compile(schema(@group <> redefine(@small)), files)

    assert {:error, [%{code: :missing_attribute}]} = compile(schema("<xs:redefine/>"), files)

    assert {:error, [%{code: :namespace_mismatch}]} =
             compile(schema(redefine(@small)), %{
               "base.xsd" => schema(@number, ~s(targetNamespace="urn:b"))
             })
  end

  test "an unrelated include cannot supply a missing original, independently conflicting revisions fail" do
    root = schema(~s(<xs:include schemaLocation="other.xsd"/>) <> redefine(@small))
    files = %{"base.xsd" => schema(""), "other.xsd" => schema(@number)}
    assert {:error, [%{code: :invalid_schema}]} = compile(root, files)

    files = %{
      "base.xsd" => schema(@number),
      "other.xsd" => schema(redefine(String.replace(@small, "9", "8")))
    }

    assert {:error, [%{code: :invalid_schema}]} = compile(root, files)
  end

  test "distinct components may be redefined across a document cycle" do
    a = schema(redefine(@attrs) <> @group <> @owner)
    b = schema(redefine(@group, "a.xsd") <> @attrs)
    assert {:ok, s} = compile(a, %{"base.xsd" => b}, base_uri: "a.xsd")
    assert :ok = Formata.validate(~s(<r code="7"><a/></r>), s)
    assert_received {:request, %{uri: "base.xsd"}}
    refute_received {:request, _}
  end

  test "unavailable annotation-only redefinitions are optional, failed lookups are cached and bounded" do
    empty = redefine("<xs:annotation/>")
    assert {:ok, _} = compile(schema(empty <> empty), %{}, max_documents: 2)
    assert_received {:request, %{kind: :redefine}}
    refute_received {:request, _}

    assert {:error, [%{code: :limit_exceeded}]} =
             compile(schema(empty <> redefine("", "b")), %{}, max_documents: 2)

    assert {:error, [%{code: :resolution_failed}]} =
             compile(schema(empty <> redefine(@small)), %{})

    assert {:error, [%{code: :resolution_failed}]} =
             Schema.xml_schema(schema(empty), resolver: fn _ -> raise "boom" end)

    assert {:error, [%{code: :resolver_required}]} = Schema.xml_schema(schema(empty))

    assert {:error, [%{kind: :schema, schema_path: [:documents, "base.xsd" | _]}]} =
             compile(schema(empty), %{"base.xsd" => "<"})
  end
end
