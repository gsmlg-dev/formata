defmodule Formata.Schema.XMLInferenceTest do
  use ExUnit.Case, async: true

  alias Formata.{Error, Schema, XML}
  alias Formata.Schema.XMLInference
  alias Formata.XML.{Document, Element, Name}

  doctest Formata.Schema.XMLInference

  @xs "http://www.w3.org/2001/XMLSchema"
  @xsi "http://www.w3.org/2001/XMLSchema-instance"

  defp roundtrip(samples, opts \\ []) do
    assert {:ok, %Document{} = doc} = XMLInference.infer(samples, opts)
    assert %Name{uri: @xs, local: "schema"} = doc.root.name
    assert {:ok, xsd} = XMLInference.generate(samples, opts)
    assert {:ok, ^xsd} = XML.encode(doc)
    assert {:ok, ^doc} = XML.decode(xsd)

    assert {:ok, %Schema{kind: :xml_schema, source: ^doc} = schema} =
             XMLInference.compile(samples, opts)

    assert {:ok, recompiled} = Schema.xml_schema(xsd)

    for instance <- List.wrap(samples), compiled <- [schema, recompiled] do
      assert :ok = Formata.validate(instance, compiled)
    end

    {xsd, schema}
  end

  defp invalid(schema, xml) do
    assert {:error, [%Error{kind: :validation}]} = Formata.validate(xml, schema)
  end

  test "combines binaries, ASTs and standalone roots into an editable XSD" do
    assert {:ok, doc} = XML.decode("<r><qty>2</qty></r>")
    samples = [doc.root, doc, "<r><qty>9</qty><unit>kg</unit></r>"]
    {xsd, schema} = roundtrip(samples)
    assert xsd =~ ~s(name="qty" type="xs:integer" minOccurs="1" maxOccurs="1")
    assert xsd =~ ~s(name="unit" type="xs:string" minOccurs="0" maxOccurs="1")
    assert :ok = Formata.validate("<r><qty>-4</qty></r>", schema)
    invalid(schema, "<r/>")
    invalid(schema, "<r><unit>kg</unit><qty>9</qty></r>")
    invalid(schema, "<r><qty>2</qty><qty>2</qty></r>")
    invalid(schema, "<r><qty>2.5</qty></r>")
  end

  test "ordered siblings use a stable topological merge with per-parent counts" do
    samples = [
      "<r><z/><m>1</m><m>2</m><a/></r>",
      "<r><z/><b/><m>-1.5</m><a/><c/></r>",
      "<r><z/><b/><a/><c/><c/></r>"
    ]

    {xsd, schema} = roundtrip(samples)
    assert {:ok, ^xsd} = XMLInference.generate(Enum.reverse(samples))
    assert xsd =~ ~s(name="m" type="xs:decimal" minOccurs="0" maxOccurs="unbounded")
    assert :ok = Formata.validate("<r><z/><a/></r>", schema)
    assert :ok = Formata.validate("<r><z/><m>1.5</m><m>1</m><m>3</m><a/></r>", schema)
    invalid(schema, "<r><z/><m>1.5</m><b/><a/></r>")
    invalid(schema, "<r><z/><a/><d/></r>")
    invalid(schema, "<r><z/><m>NaN</m><a/></r>")
  end

  test "breaks ties lexically for disjoint optional children and preserves Unicode names" do
    samples = ["<根><雪>1</雪></根>", "<根><茶>茶</茶></根>"]
    {xsd, schema} = roundtrip(samples)
    assert {:ok, ^xsd} = XMLInference.generate(Enum.reverse(samples))
    assert :ok = Formata.validate("<根><茶>绿</茶><雪>2</雪></根>", schema)
    invalid(schema, "<根><雪>2</雪><茶>绿</茶></根>")
  end

  test "identically named elements at different paths keep distinct types" do
    sample = "<r><p><v>true</v></p><q><v>42</v></q></r>"
    {_, schema} = roundtrip(sample)
    assert :ok = Formata.validate("<r><p><v>false</v></p><q><v>-8</v></q></r>", schema)
    invalid(schema, "<r><p><v>42</v></p><q><v>true</v></q></r>")
  end

  test "conflicting singleton orders allow permutations and preserve required fields" do
    {xsd, schema} = roundtrip(["<r><a/><b/><c/></r>", "<r><b/><a/></r>"])
    assert xsd =~ "<xs:all>"
    assert :ok = Formata.validate("<r><c/><a/><b/></r>", schema)
    invalid(schema, "<r><b/></r>")
    invalid(schema, "<r><a/><b/><b/></r>")
  end

  test "interleaved repetitions infer a choice with or without empty content" do
    sample = "<r><x>1</x><y>true</y><x>3</x></r>"
    {xsd, schema} = roundtrip(sample)
    assert xsd =~ ~s(<xs:choice minOccurs="1" maxOccurs="unbounded">)
    assert :ok = Formata.validate("<r><y>false</y><x>2</x></r>", schema)
    invalid(schema, "<r/>")
    invalid(schema, "<r><z/></r>")
    invalid(schema, "<r><x>abc</x></r>")
    {xsd, _} = roundtrip([sample, "<r/>"])
    assert xsd =~ ~s(<xs:choice minOccurs="0" maxOccurs="unbounded">)
  end

  test "leaf attributes and scalar values merge across repeated records" do
    sample = ~s(<r><p id="0008" active="true">42</p><p id="0009">3.14</p></r>)
    {xsd, schema} = roundtrip(sample)
    assert xsd =~ ~s(<xs:extension base="xs:decimal">)
    assert xsd =~ ~s(name="active" type="xs:boolean" use="optional")
    assert xsd =~ ~s(name="id" type="xs:string" use="required")
    assert :ok = Formata.validate(~s(<r><p id="AZ" active="false">-2</p></r>), schema)
    invalid(schema, "<r><p>3.14</p></r>")
    invalid(schema, ~s(<r><p id="AZ" active="no">3.14</p></r>))
    invalid(schema, ~s(<r><p id="AZ" unknown="x">3.14</p></r>))
    invalid(schema, ~s(<r><p id="AZ">no</p></r>))
  end

  test "recognizes calendar values conservatively, widens incompatible or empty values" do
    for {value, type} <- [
          {"2024-02-29", "date"},
          {"2024-02-29T10:30:00Z", "dateTime"},
          {"10:30:00+08:00", "time"},
          {"2023-02-29", "string"},
          {"2024-02-29 ", "string"},
          {"true", "boolean"},
          {"0", "integer"},
          {"1", "integer"},
          {"-0.001", "decimal"},
          {"007", "string"},
          {" 2", "string"},
          {"", "string"},
          {String.duplicate("1", 257), "string"}
        ] do
      {xsd, _} = roundtrip("<v>#{value}</v>")
      assert xsd =~ ~s(type="xs:#{type}")
    end

    {xsd, _} = roundtrip(["<v>42</v>", "<v>true</v>"])
    assert xsd =~ ~s(type="xs:string")
    {xsd, _} = roundtrip(["<v>42</v>", "<v/>"])
    assert xsd =~ ~s(type="xs:string")
  end

  test "the lossless string option affects scalar content and attributes only" do
    {xsd, schema} = roundtrip(~s(<r id="7"><x>true</x></r>), types: :string)
    refute xsd =~ "xs:integer"
    refute xsd =~ "xs:boolean"
    assert :ok = Formata.validate(~s(<r id="A"><x> hello </x></r>), schema)
    invalid(schema, "<r><x>hello</x></r>")
    invalid(schema, ~s(<r id="A"><y>hello</y></r>))
  end

  test "CDATA and adjacent text form one value while comments and PIs are ignored" do
    {xsd, _} = roundtrip("<r>1<!--a--><![CDATA[2]]><?p data?>3</r>")
    assert xsd =~ ~s(type="xs:integer")
    {xsd, schema} = roundtrip("<r>\n <!-- comment --> <a/>\n</r>")
    refute xsd =~ "mixed="
    invalid(schema, "<r>unexpected<a/></r>")
  end

  test "mixed text may be present in a different occurrence than child elements" do
    {xsd, schema} = roundtrip(["<p><![CDATA[Hi]]></p>", "<p><b>2</b></p>"])
    assert xsd =~ ~s(mixed="true")
    assert :ok = Formata.validate("<p>Hi <b>4</b>!</p>", schema)
    invalid(schema, "<p><b>no</b></p>")
  end

  test "merges prefixes by namespace and keeps unqualified names distinct" do
    samples = [
      ~s(<r xmlns="urn:items" xmlns:i="urn:items" i:id="3" id="free"><v>42</v><v xmlns="">true</v></r>),
      ~s(<a:r xmlns:a="urn:items" id="code" a:id="4"><a:v>3</a:v><v>false</v></a:r>)
    ]

    {xsd, schema} = roundtrip(samples)
    assert {:ok, ^xsd} = XMLInference.generate(Enum.reverse(samples))
    assert xsd =~ ~s(targetNamespace="urn:items")
    assert xsd =~ ~s(type="xs:integer" form="qualified")
    invalid(schema, ~s(<a:r xmlns:a="urn:items" id="code"><a:v>3</a:v><v>true</v></a:r>))
    invalid(schema, ~s(<a:r xmlns:a="urn:items" id="code" a:id="4"><v>3</v><a:v>true</a:v></a:r>))
  end

  test "escapes target namespaces and allows observed XML namespace attributes only" do
    sample = ~s(<r xmlns="urn:x?a=1&amp;b=2" xml:lang="zh">88</r>)
    {xsd, schema} = roundtrip(sample)
    assert xsd =~ ~s(targetNamespace="urn:x?a=1&amp;b=2")

    assert :ok =
             Formata.validate(~s(<r xmlns="urn:x?a=1&amp;b=2" xml:base="urn:base">42</r>), schema)

    invalid(schema, ~s(<r xmlns="urn:x?a=1&amp;b=2" xmlns:f="urn:f" f:lang="zh">42</r>))
  end

  test "nilled elements contribute attributes but do not weaken content requirements" do
    prefix = ~s(<r xmlns:xsi="#{@xsi}" xsi:noNamespaceSchemaLocation="file:///ignored.xsd">)
    sample = prefix <> ~s(<x id="1" xsi:nil="1"/><x id="2"><n>4</n></x></r>)
    {xsd, schema} = roundtrip(sample)
    assert xsd =~ ~s(nillable="true")
    refute xsd =~ "ignored.xsd"
    invalid(schema, prefix <> ~s(<x id="1"/></r>))
    invalid(schema, prefix <> ~s(<x xsi:nil="true"/></r>))
    invalid(schema, prefix <> ~s(<x id="1" xsi:nil="true">42</x></r>))

    assert {:error, [%{code: :nil_content, details: %{sample: 0}}]} =
             XMLInference.infer(~s(<n xmlns:xsi="#{@xsi}" xsi:nil="true">3</n>))
  end

  test "rejects incompatible roots, foreign names and unresolved xsi:type with a sample location" do
    for {sample, code, path} <- [
          {"<s/>", :root_mismatch, []},
          {~s(<r xmlns="urn:b"/>), :root_mismatch, []},
          {~s(<r><a xmlns="urn:a"/></r>), :unsupported_namespace, [:children, 0]},
          {~s(<r xmlns:a="urn:a"><b a:x="1"/></r>), :unsupported_namespace,
           [:children, 0, :attributes, 0]},
          {~s(<r xmlns:xsi="#{@xsi}" xsi:type="T"/>), :unsupported_xsi_attribute,
           [:attributes, 0]}
        ] do
      assert {:error, [%{code: ^code, path: ^path, details: %{sample: 1}}]} =
               XMLInference.infer(["<r/>", sample])
    end
  end

  test "rejects attributes that XSD 1.0 cannot declare" do
    assert {:error, [%{code: :unsupported_attribute, path: [:attributes, 0]}]} =
             XMLInference.infer(~s(<a:r xmlns:a="urn:r" a:xmlns="reserved"/>))
  end

  test "requires valid sample inputs and a unique, supported option list" do
    for sample <- [[], nil, [:atom], ["<r/>" | :bad], 7] do
      assert {:error, [%{code: :invalid_input}]} = XMLInference.compile(sample)
    end

    assert {:error, [%{kind: :parse, details: %{sample: 1}}]} =
             XMLInference.generate(["<r/>", "<r>"])

    assert {:error, [%{kind: :encode, details: %{sample: 0}}]} =
             XMLInference.generate(%Element{name: %Name{local: "bad name"}})

    assert {:error, [_]} = XMLInference.generate("<!DOCTYPE r SYSTEM 'file:///ignored'><r/>")

    for opts <- [
          nil,
          :bad,
          [types: :float],
          [types: :infer, types: :string],
          [resolver: &Function.identity/1],
          [max_samples: 0],
          [max_depth: -1]
        ] do
      assert {:error, [%{code: :invalid_option}]} = XMLInference.generate("<r/>", opts)
    end
  end

  test "sample budgets include ASTs, prologs, epilogs, attributes and repeated inputs" do
    assert {:ok, doc} = XML.decode("<!--p--><r/><?end?>")
    assert {:ok, _} = XMLInference.infer([doc, "<r/>"], max_nodes: 4, max_samples: 2)
    assert {:ok, _} = XMLInference.infer([doc.root, "<r/>"], max_bytes: 8, max_fields: 1)

    for {samples, limit, value} <- [
          {[doc, "<r/>"], :max_samples, 1},
          {[doc, "<r/>"], :max_nodes, 3},
          {["<r/>", doc.root], :max_bytes, 7},
          {"<r><a/></r>", :max_depth, 0},
          {~s(<r a="1"/>), :max_attributes, 0},
          {~s(<r><a b="1"/></r>), :max_fields, 2},
          {"<r/>", :max_output_bytes, 10},
          {"<r><a/></r>", :max_operations, 1}
        ] do
      assert {:error, [%{code: :limit_exceeded, details: %{limit: ^limit}}]} =
               XMLInference.generate(samples, [{limit, value}])
    end
  end

  test "named types keep generated documents shallow for deeply nested samples" do
    sample = String.duplicate("<n>", 100) <> "<v>1</v>" <> String.duplicate("</n>", 100)
    assert {:ok, xsd} = XMLInference.generate(sample)
    assert {:ok, _} = XML.decode(xsd, max_depth: 4)
    assert {:ok, schema} = Schema.xml_schema(xsd)
    assert :ok = Formata.validate(sample, schema)
  end

  @python System.get_env("FORMATA_XPATH_REFERENCE_PYTHON") || System.find_executable("python3")
  unless @python &&
           match?(
             {_, 0},
             System.cmd(@python, ["-I", "-c", "from lxml import etree"], stderr_to_stdout: true)
           ) do
    @tag skip: "install test-only lxml for independent XML Schema checks"
  end

  @tag :python
  test "libxml2 compiles generated XSD and agrees on positive and negative instances" do
    cases = [
      {["<r><z/><a/></r>", "<r><z/><b/><a/></r>"], ["<r><a/><z/></r>", "<r/>"]},
      {["<r><a/><b/></r>", "<r><b/><a/></r>"], ["<r><a/></r>", "<r><a/><a/><b/></r>"]},
      {["<r><a/><b>2</b><a/></r>"], ["<r><b>x</b></r>", "<r/>"]},
      {["<p>Hi <b>1</b></p>", "<p>!</p>"], ["<p><b>x</b></p>", "<p><u/></p>"]},
      {[~s(<v id="3">4.2</v>), ~s(<v id="7">-3</v>)], ["<v>1</v>", ~s(<v id="1">x</v>)]},
      {[~s(<v xml:lang="en">true</v>)], ["<v>yes</v>"]},
      {[
         ~s(<r xmlns:n="urn:a" xmlns="urn:a" id="free" n:id="5"><v>3</v><v xmlns="">false</v></r>)
       ], [~s(<r xmlns="urn:a" id="5"><v>4</v><v xmlns="">false</v></r>)]},
      {[~s(<n xmlns:xsi="#{@xsi}" xsi:nil="true"/>), "<n>2024-02-29</n>"],
       ["<n>2023-02-29</n>", "<n/>"]}
    ]

    rows =
      for {samples, rejected} <- cases do
        {xsd, schema} = roundtrip(samples)
        for instance <- rejected, do: invalid(schema, instance)
        [xsd, samples, rejected]
      end

    script = ~S"""
    import json, sys
    from lxml import etree
    parser = etree.XMLParser(resolve_entities=False, no_network=True)
    def xml(source):
        return etree.fromstring(source.encode(), parser)
    for xsd, accepted, rejected in json.loads(sys.argv[1]):
        schema = etree.XMLSchema(xml(xsd))
        for sample in accepted:
            schema.assertValid(xml(sample))
        for sample in rejected:
            if schema.validate(xml(sample)):
                raise ValueError(("unexpected acceptance", sample, xsd))
    """

    {out, status} =
      System.cmd(@python, ["-I", "-c", script, JSON.encode!(rows)], stderr_to_stdout: true)

    assert status == 0, out
  end
end
