defmodule Formata.Schema.XMLSchema.PatternBlocksTest do
  use ExUnit.Case, async: true

  alias Formata.Schema
  alias Formata.Schema.XMLSchema.Pattern

  test "block escapes use exact names and inclusive code point ranges" do
    for {name, first, last} <- [
          {"BasicLatin", 0x0000, 0x007F},
          {"Latin-1Supplement", 0x0080, 0x00FF},
          {"LatinExtended-A", 0x0100, 0x017F},
          {"Greek", 0x0370, 0x03FF},
          {"GreekandCoptic", 0x0370, 0x03FF},
          {"CyrillicSupplementary", 0x0500, 0x052F},
          {"CombiningMarksforSymbols", 0x20D0, 0x20FF},
          {"CombiningDiacriticalMarksforSymbols", 0x20D0, 0x20FF},
          {"CJKUnifiedIdeographsExtensionA", 0x3400, 0x4DB5},
          {"CJKUnifiedIdeographs", 0x4E00, 0x9FFF},
          {"HangulSyllables", 0xAC00, 0xD7A3},
          {"PrivateUse", 0xE000, 0xF8FF},
          {"ArabicPresentationForms-B", 0xFE70, 0xFEFE},
          {"OldItalic", 0x10300, 0x1032F},
          {"MusicalSymbols", 0x1D100, 0x1D1FF},
          {"Emoticons", 0x1F600, 0x1F64F},
          {"CJKUnifiedIdeographsExtensionB", 0x20000, 0x2A6DF},
          {"CJKUnifiedIdeographsExtensionI", 0x2EBF0, 0x2EE5F},
          {"Tags", 0xE0000, 0xE007F}
        ] do
      positive = compile!("\\p{Is#{name}}")
      negative = compile!("\\P{Is#{name}}")

      for cp <- [first - 1, first, last, last + 1], cp > 0, cp not in 0xD800..0xDFFF do
        inside = cp in first..last
        assert Pattern.matches?(positive, <<cp::utf8>>) == inside, inspect({name, cp})
        assert Pattern.matches?(negative, <<cp::utf8>>) != inside, inspect({name, cp})
      end
    end
  end

  test "Specials includes both XSD ranges without swallowing the interval between" do
    positive = compile!(~S"\p{IsSpecials}+")
    negative = compile!(~S"[\P{IsSpecials}]+")
    assert Pattern.matches?(positive, "\uFEFF\uFFF0\uFFFD")
    refute Pattern.matches?(negative, "\uFEFF")
    assert Pattern.matches?(negative, "\uFEFE\uFF00\uFFEF")
    refute Pattern.matches?(positive, "\uFF00")
    assert {:error, :limit_exceeded, _} = Pattern.compile(~S"[\p{IsSpecials}]{2049}")
  end

  test "surrogate blocks never consume a scalar or an invalid UTF-8 byte sequence" do
    for name <- ["HighSurrogates", "LowSurrogates", "HighPrivateUseSurrogates"] do
      refute Pattern.matches?(compile!("\\p{Is#{name}}"), "🙂")
      assert Pattern.matches?(compile!("\\P{Is#{name}}"), "🙂")
      refute Pattern.matches?(compile!("\\P{Is#{name}}"), <<0xED, 0xA0, 0x80>>)
    end
  end

  test "blocks compose with subtraction, complement and repetition" do
    pattern = compile!(~S"[\p{IsGreek}-[\P{Lu}]]+\p{IsEmoticons}{2}")
    assert Pattern.matches?(pattern, "ΑΒΓ😄🙂")
    refute Pattern.matches?(pattern, "αβγ😄🙂")
    refute Pattern.matches?(pattern, "ΑΒΓ😄")
    refute Pattern.matches?(pattern, "ABC😄🙂")
    assert {^pattern, []} = Code.eval_quoted(Macro.escape(pattern))
  end

  test "a trailing literal hyphen can precede a class subtraction" do
    for source <- [~S"[a-z--[b-z]]", ~S"[a--[b]]", ~S"[\p{IsBasicLatin}--[b-z]]"] do
      pattern = compile!(source)
      assert Pattern.matches?(pattern, "-")
      assert Pattern.matches?(pattern, "a")
      refute Pattern.matches?(pattern, "b")
    end

    assert {:error, :invalid_pattern, _} = Pattern.compile("[a-b-c]")
  end

  test "malformed escapes, unrecognized names and block range endpoints fail compilation" do
    for bad <- [
          ~S"\p{Is}",
          ~S"\P{IsFoo}",
          ~S"\p{IsGreek }",
          ~S"\p{IsGreek_and_Coptic}",
          ~S"\P{IsLatin-1 Supplement}",
          ~S"\p{Isbasiclatin}",
          ~S"\p{IsLatin}",
          ~S"\p{IsGreek",
          ~S"[\p{IsBasicLatin}-z]",
          ~S"[a-\P{IsGreek}]"
        ],
        do: assert({:error, :invalid_pattern, _} = Pattern.compile(bad), bad)
  end

  test "public schema APIs check block facets against decoded XML characters" do
    source = ~S"""
    <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">
      <xs:element name="code">
        <xs:simpleType><xs:restriction base="xs:string">
          <xs:pattern value="[\p{IsCJKUnifiedIdeographs}\p{IsHiragana}]+\P{IsBasicLatin}"/>
        </xs:restriction></xs:simpleType>
      </xs:element>
    </xs:schema>
    """

    assert {:ok, schema} = Schema.xml_schema(source)
    assert :ok = Formata.validate("<code>雪あ&#x1F642;</code>", schema)
    assert {:error, [%{code: :pattern}]} = Formata.validate("<code>雪あa</code>", schema)

    assert {:error, [%{kind: :schema, code: :invalid_pattern}]} =
             Schema.xml_schema(String.replace(source, "IsHiragana", "IsUnknown"))
  end

  defp compile!(source) do
    assert {:ok, p} = Pattern.compile(source)
    p
  end
end
