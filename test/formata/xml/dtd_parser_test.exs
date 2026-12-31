defmodule Formata.XML.DTDParserTest do
  use ExUnit.Case, async: true

  alias Formata.XML.DTD.{AST, Parser}
  alias Formata.XML.DTD.AST.{Attribute, Element, Entity}

  @limits %{max_dtd_declarations: 16, max_dtd_depth: 4}

  defp subset(body, limits \\ @limits), do: Parser.parse("<!DOCTYPE r [#{body}]>", limits)

  defp offset(source, literal) do
    {i, _} = :binary.match(source, literal)
    i
  end

  test "DOCTYPE names, comments and processing instructions" do
    for declaration <- [
          "<!DOCTYPE\tp:图书>",
          "<!DOCTYPE p:图书 [ ] >",
          "<!DOCTYPE p:图书[<?目标?> <!-- ]> --><!-- %p; --> <?pi ' ]> ?>]>"
        ] do
      assert {:ok, %AST{name: "p:图书", declarations: []}} = Parser.parse(declaration, @limits)
    end
  end

  test "raw lexical values and byte offsets survive multi-byte names and line breaks" do
    source =
      "<!DOCTYPE p:根 [\r\n<!ENTITY 雪 '甲\r\n&gt; &#x1F98A; &foo; ]> <i/>'>" <>
        "<!ATTLIST p:根 xmlns:p CDATA 'urn:test' k:a CDATA #FIXED \"&雪; \t100%\">" <>
        "<!ATTLIST p:根><!ENTITY 雪 'second'>]>"

    assert {:ok,
            %AST{
              name: "p:根",
              declarations: [
                %Entity{name: "雪", value: "甲\r\n&gt; &#x1F98A; &foo; ]> <i/>"} = entity,
                %Attribute{element: "p:根", name: "xmlns:p", default: {:value, "urn:test"}},
                %Attribute{element: "p:根", name: "k:a", default: {:fixed, "&雪; \t100%"}} = attr,
                %Entity{name: "雪", value: "second"}
              ]
            }} = Parser.parse(source, @limits)

    assert entity.offset == offset(source, "<!ENTITY")
    assert entity.value_offset == offset(source, "甲")
    assert attr.offset == offset(source, "k:a")
    assert attr.value_offset == offset(source, "&雪;")
  end

  test "attribute types, enumeration Nmtokens and default declarations" do
    text = """
    <!ATTLIST r
      label CDATA #IMPLIED
      id ID #REQUIRED
      target IDREF #IMPLIED
      targets IDREFS #IMPLIED
      img ENTITY #IMPLIED
      imgs ENTITIES #IMPLIED
      data NMTOKEN #IMPLIED
      tags NMTOKENS #IMPLIED
      rank ( 0 | 1st | - | . | :n | 雪 ) '0'
      media NOTATION (png| jpeg ) #IMPLIED>
    """

    assert {:ok, %AST{declarations: [label, id | _] = attrs}} = subset(text)

    assert [
             :cdata,
             :id,
             :idref,
             :idrefs,
             :entity,
             :entities,
             :nmtoken,
             :nmtokens,
             {:enumeration, ["0", "1st", "-", ".", ":n", "雪"]},
             {:notation, ["png", "jpeg"]}
           ] == Enum.map(attrs, & &1.type)

    assert %Attribute{default: :implied, value_offset: nil} = label
    assert %Attribute{default: :required, value_offset: nil} = id
  end

  test "model grouping and cardinalities are retained for later validation" do
    models = """
    <!ELEMENT r (h?, ( p:a+ | b | c )*, t)+>
    <!ELEMENT h ( #PCDATA )>
    <!ELEMENT p:a (#PCDATA|i|p:b)*>
    <!ELEMENT b (#PCDATA)*>
    <!ELEMENT c EMPTY>
    <!ELEMENT t ANY>
    <!ELEMENT i (t)>
    """

    assert {:ok, %AST{declarations: [%Element{name: "r", model: model} | rest]}} = subset(models)

    assert {:one_or_more,
            {:sequence,
             [
               {:optional, {:name, "h"}},
               {:zero_or_more,
                {:choice, [{:one_or_more, {:name, "p:a"}}, {:name, "b"}, {:name, "c"}]}},
               {:name, "t"}
             ]}} == model

    assert [
             {:mixed, []},
             {:zero_or_more, {:mixed, ["i", "p:b"]}},
             {:zero_or_more, {:mixed, []}},
             :empty,
             :any,
             {:sequence, [{:name, "t"}]}
           ] == Enum.map(rest, & &1.model)
  end

  test "malformed content models do not mix choices, sequences or mixed content" do
    for model <- [
          "a",
          "(a|b,c)",
          "(a,b|c)",
          "(,a)",
          "()",
          "(a|)",
          "(a b)",
          "(a*) ?",
          "(a?+)",
          "(a)++",
          "(#PCDATA|i)",
          "(#PCDATA) ?",
          "(#PCDATA|i)*?",
          "(#PCDATA|i*)*",
          "(#PCDATA|i) *",
          "(#PCDATA|#PCDATA)*",
          "((#PCDATA))",
          "(a,,b)",
          "((a)",
          "EMPTY*",
          "ANY+"
        ] do
      assert {:error, :syntax, _, _, _} = subset("<!ELEMENT r #{model}>"), model
    end
  end

  test "reject malformed declarations, names, PIs, comments, literals and separators" do
    for raw <- [
          "<!DOCTYPE>",
          "<!DOCTYPE :name>",
          "<!DOCTYPE a:b:c>",
          "<!DOCTYPE foo !>",
          "<!DOCTYPE foo [] >trailing",
          "<!DOCTYPE foo [>"
        ] do
      assert {:error, :syntax, _, _, _} = Parser.parse(raw, @limits)
    end

    for raw <- [
          "<![CDATA[]]>",
          "<!ENTITY% name 'value'>",
          "<!ENTITY name 'Snow%Man'>",
          "<!ENTITY a:b 'x'>",
          "<!ENTITY a'x'>",
          "<!ENTITY a 'x>",
          "<!ENTITY a 'x' junk>",
          "<!ELEMENT a: EMPTY>",
          "<!ATTLIST r a CDATA '<'>",
          "<!ATTLIST r a ID #FIXED'a'>",
          "<!ATTLIST r a CDATA 'x'b CDATA 'y'>",
          "<!ATTLIST r a CDATA #IMPLIEDb ID #IMPLIED>",
          "<!ATTLIST r a IDx #IMPLIED>",
          "<!ATTLIST r a NOTATION(x|y) #IMPLIED>",
          "<!ATTLIST r a NOTATION (1|y) #IMPLIED>",
          "<!ATTLIST r a (a|b|) #IMPLIED>",
          "<!ATTLIST r a () #IMPLIED>",
          "<!ATTLIST r a (x|a+b) #IMPLIED>",
          "<?xMl?>",
          "<?a=1?>",
          "<?p:target?>",
          "<!-- illegal -- comment -->",
          "<!-- unterminated",
          "<?pi unfinished",
          "<r/>"
        ] do
      assert {:error, :syntax, _, _, _} = subset(raw), raw
    end
  end

  test "invalid references point at the original ampersand even in unused values" do
    for prefix <- ["<!ENTITY x '", "<!ATTLIST r a CDATA '"],
        {bad, code} <- [
          {"&x", :invalid_reference},
          {"&;", :invalid_reference},
          {"&p:q;", :invalid_reference},
          {"&#x;", :invalid_reference},
          {"&#0;", :invalid_character},
          {"&#xDFFF;", :invalid_character}
        ] do
      source = "<!DOCTYPE r [#{prefix}雪\r\n#{bad}'>]>"
      pos = offset(source, "&")
      assert {:error, ^code, _, ^pos, %{}} = Parser.parse(source, @limits)
    end
  end

  test "external identifiers and unsupported DTD constructs are rejected explicitly" do
    for raw <- [
          "<!DOCTYPE r SYSTEM 'schema.dtd'>",
          "<!DOCTYPE r PUBLIC 'id' 'schema.dtd' [ ]>",
          "<!DOCTYPE r [<!ENTITY e SYSTEM 'a.xml'>]>",
          "<!DOCTYPE r [<!ENTITY e PUBLIC 'id' 'a.xml' NDATA txt>]>"
        ] do
      assert {:error, :external_entity, _, _, _} = Parser.parse(raw, @limits)
    end

    for raw <- [
          "<!ENTITY % e 'x'>",
          "%e;",
          "<!ENTITY e '%foo;'>",
          "<!ELEMENT r (%child;)>",
          "<!NOTATION txt SYSTEM 'x'>",
          "<![IGNORE[ignored]]>"
        ] do
      assert {:error, :unsupported_dtd, _, _, _} = subset(raw)
    end
  end

  test "declaration and nesting budgets are enforced before descending" do
    limits = %{max_dtd_declarations: 3, max_dtd_depth: 2}
    declarations = "<!ELEMENT r ((i))><!ENTITY e '1'><!ATTLIST r a CDATA 'x'"
    assert {:ok, _} = subset(declarations <> ">", limits)
    source = "<!DOCTYPE r [#{declarations} b ID #IMPLIED>]>"
    at = offset(source, "b ID")

    assert {:error, :limit_exceeded, _, ^at, %{limit: :max_dtd_declarations, max: 3, actual: 4}} =
             Parser.parse(source, limits)

    assert {:error, :limit_exceeded, _, _, %{limit: :max_dtd_depth, max: 2, actual: 3}} =
             subset("<!ELEMENT r " <> String.duplicate("(", 4000), limits)
  end
end
