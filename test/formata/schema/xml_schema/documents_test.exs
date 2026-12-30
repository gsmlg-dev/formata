defmodule Formata.Schema.XMLSchema.DocumentsTest do
  use ExUnit.Case, async: true

  alias Formata.{Error, Schema, XML}

  @xs "http://www.w3.org/2001/XMLSchema"
  @decl ~s(<xs:element name="n" type="xs:int"/>)

  defp schema(content, attrs \\ ""),
    do: ~s(<xs:schema xmlns:xs="#{@xs}" #{attrs}>#{content}</xs:schema>)

  defp include(loc), do: ~s(<xs:include schemaLocation="#{loc}"/>)

  defp resolver(files) do
    fn req ->
      send(self(), {:request, req})
      Map.fetch(files, req.uri)
    end
  end

  test "cycles and diamonds resolve once and do not retain the resolver" do
    base = "https://schemas.invalid/root.xsd"
    a = "https://schemas.invalid/parts/a.xsd"
    b = "https://schemas.invalid/b.xsd"
    root = schema(include("./parts/a.xsd") <> include("b.xsd"))
    files = %{a => schema(include("../b.xsd")), b => schema(include("root.xsd") <> @decl)}

    assert {:ok, result} =
             Schema.xml_schema(root, base_uri: base, resolver: resolver(files), max_documents: 3)

    assert result.options == [base_uri: base, max_documents: 3]

    assert_received {:request,
                     %{
                       kind: :include,
                       base_uri: ^base,
                       uri: ^a,
                       location: "./parts/a.xsd",
                       namespace: nil
                     }}

    assert_received {:request, %{uri: ^b, base_uri: ^a}}
    assert :ok = Formata.validate("<n>1</n>", result)

    assert {:error, [%Error{schema_path: [:documents, ^b, :children, 1]}]} =
             Formata.validate("<n>x</n>", result)

    refute_received {:request, _}
  end

  test "relative catalog identifiers preserve leading parent segments" do
    files = %{"../parts/a.xsd" => schema(include("../../n.xsd")), "../../n.xsd" => schema(@decl)}

    assert :ok =
             Schema.check(:xml_schema, schema(include("./../parts/a.xsd")),
               base_uri: "root.xsd",
               resolver: resolver(files)
             )
  end

  test "a chameleon include adopts each target with its own local forms" do
    shared =
      schema(
        """
        <xs:simpleType name="Count"><xs:restriction base="xs:positiveInteger"/></xs:simpleType>
        <xs:element name="box"><xs:complexType><xs:sequence>
          <xs:element name="n" type="Count"/>
        </xs:sequence></xs:complexType></xs:element>
        """,
        ~s(elementFormDefault="qualified")
      )

    files = %{
      "a" => schema(include("types"), ~s(targetNamespace="urn:a")),
      "b" => schema(include("types"), ~s(targetNamespace="urn:b")),
      "types" => shared
    }

    root =
      schema("""
      <xs:import namespace="urn:a" schemaLocation="a"/>
      <xs:import namespace="urn:b" schemaLocation="b"/>
      """)

    assert {:ok, result} = Schema.xml_schema(root, resolver: resolver(files))

    for ns <- ["urn:a", "urn:b"] do
      assert :ok = Formata.validate(~s(<box xmlns="#{ns}"><n>1</n></box>), result)

      assert {:error, _} =
               Formata.validate(~s(<box xmlns="#{ns}"><n xmlns="">1</n></box>), result)

      assert {:error, _} = Formata.validate(~s(<box xmlns="#{ns}"><n>0</n></box>), result)
    end

    assert_received {:request, %{uri: "types"}}
    refute_received {:request, %{uri: "types"}}

    assert {:error, [%{code: :limit_exceeded, details: %{limit: :max_documents}}]} =
             Schema.xml_schema(root, resolver: resolver(files), max_documents: 4)
  end

  test "imports without locations use the namespace and accept AST inputs" do
    root =
      schema(
        """
        <xs:import/>
        <xs:element name="count" type="Count"/>
        """,
        ~s(targetNamespace="urn:sample")
      )

    assert {:ok, doc} =
             XML.decode(
               schema(
                 ~s(<xs:simpleType name="Count"><xs:restriction base="xs:int"/></xs:simpleType>)
               )
             )

    for tree <- [doc, doc.root] do
      assert {:ok, result} = Schema.xml_schema(root, resolver: resolver(%{nil => tree}))
      assert_received {:request, %{kind: :import, namespace: nil, location: nil, uri: nil}}
      assert :ok = Formata.validate(~s(<count xmlns="urn:sample">3</count>), result)
    end
  end

  test "each document must import the namespaces it references" do
    root = schema(~s(<xs:import namespace="urn:b" schemaLocation="b"/>) <> include("a"))

    files = %{
      "a" => schema(~s(<xs:element name="n" type="b:Count"/>), ~s(xmlns:b="urn:b")),
      "b" =>
        schema(
          ~s(<xs:simpleType name="Count"><xs:restriction base="xs:int"/></xs:simpleType>),
          ~s(targetNamespace="urn:b")
        )
    }

    assert {:error, [%Error{code: :namespace_not_imported, schema_path: [:documents, "a" | _]}]} =
             Schema.xml_schema(root, resolver: resolver(files))
  end

  test "malformed directives, incompatible targets and duplicate declarations fail" do
    for {content, expected} <- [
          {include("other"), :namespace_mismatch},
          {~s(<xs:import namespace="urn:b" schemaLocation="other"/>), :namespace_mismatch},
          {~s(<xs:import schemaLocation="other"/>), :invalid_import},
          {~s(<xs:include/>), :missing_attribute},
          {include("a#part"), :invalid_location},
          {@decl <> include("a"), :invalid_schema},
          {include("a") <> @decl, :duplicate_declaration},
          {~s(<xs:element id="a" name="x"/><xs:element id="a" name="y"/>), :invalid_schema}
        ] do
      files = %{"a" => schema(@decl), "other" => schema("", ~s(targetNamespace="urn:a"))}

      assert {:error, [%{kind: :schema, code: ^expected}]} =
               Schema.xml_schema(schema(content), resolver: resolver(files))
    end
  end

  test "resolution failures keep the reference or external document path" do
    root = schema(include("part"))

    for fun <- [
          fn _ -> raise "no" end,
          fn _ -> throw(:error) end,
          fn _ -> :missing end,
          fn _ -> {:error, :denied} end
        ] do
      assert {:error,
              [
                %{
                  code: :resolution_failed,
                  schema_path: [:children, 0],
                  details: %{request: %{uri: "part"}}
                }
              ]} =
               Schema.xml_schema(root, resolver: fun)
    end

    for bad <- ["<", "<other/>", nil, "<!DOCTYPE schema><schema/>"] do
      assert {:error, [%{kind: :schema, schema_path: [:documents, "part" | _]} | _]} =
               Schema.xml_schema(root, resolver: resolver(%{"part" => bad}))
    end

    for opts <- [[resolver: &Map.fetch/2], [base_uri: ""], [max_documents: 0]] do
      assert {:error, [%{code: :invalid_option} | _]} = Schema.xml_schema(root, opts)
    end
  end

  test "the byte budget covers the complete graph and capacity is checked before resolution" do
    root = schema(include("part"))
    part = schema(@decl)
    bytes = byte_size(root) + byte_size(part)
    lookup = resolver(%{"part" => part})

    assert {:error, [%{code: :limit_exceeded}]} =
             Schema.xml_schema(root, resolver: lookup, max_documents: 1)

    refute_received {:request, _}
    assert {:ok, _} = Schema.xml_schema(root, resolver: lookup, max_bytes: bytes)

    assert {:error, [%{code: :limit_exceeded, details: %{limit: :max_bytes}}]} =
             Schema.xml_schema(root, resolver: lookup, max_bytes: bytes - 1)
  end
end
