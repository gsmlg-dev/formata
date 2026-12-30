defmodule Formata.Schema.XMLSchema.PatternLegacyTest do
  use ExUnit.Case, async: true

  alias Formata.Schema
  alias Formata.Schema.XMLSchema.Pattern

  test "only legacy mode allows an omitted minimum and literal dashes between ranges" do
    for source <- ["[a-c-1-4x-z-7-9]*", "[^a-d-b-c]", "[a-a-x-x]+", "[0-9]{,5}"] do
      assert {:error, :invalid_pattern, _} = Pattern.compile(source)
      assert {:error, :invalid_pattern, _} = Pattern.compile(source, :standard)
      assert {:ok, _} = Pattern.compile(source, :legacy)
    end

    check("[a-c-1-4x-z-7-9]*", ["", "-", "a-1z-8", "b4y9"], ["e", "6", "A"])
    check("[^a-d-b-c]", ["q", "5"], ["-", "a", "b", "c", "d"])
    check("[a-a-x-x]+", ["a--x", "x", "-"], ["", "j"])
    check("([0-9]{,3})", ["", "1", "123"], ["1234", "a"])
    check("a{,0}", [""], ["a"])
  end

  test "legacy mode keeps subtraction, catches malformed ranges and enforces limits" do
    check("[a-c-0-3-[b2]]", ["a", "-", "1"], ["b", "2", "9"])
    check(~S"[\p{IsGreek}-[α]]", ["β"], ["α", "a"])

    for source <- [
          "a{,}",
          "a{,1,2}",
          "a{, 3}",
          "[a--b]",
          "[a-b-c]",
          "[a-b-z-a]",
          ~S"[\p{IsGreek}-a-z]",
          ~S"[a-b-\d-f]",
          ~S"[a-b-c-\s]",
          "[a-d-[ab]-x-z]"
        ] do
      assert {:error, :invalid_pattern, _} = Pattern.compile(source, :legacy), source
    end

    for source <- ["a{,9999999}", "(a{,100}){,100}", String.duplicate("(", 33)] do
      assert {:error, :limit_exceeded, _} = Pattern.compile(source, :legacy), source
    end
  end

  test "legacy digit and word classes use the Unicode 3.2 general categories" do
    for source <- [~S"\d", ~S"\p{Nd}", ~S"[^\D]", ~S"[^\P{Nd}]"] do
      check(source, ["0", "፩", "፱", "𝟎"], ["௦", "A", " "])
    end

    for source <- [~S"\w", ~S"[^\W]", ~S"[\p{L}\p{M}\p{N}\p{S}]"] do
      check(source, ["Ƞ", "⌈", "⌉", "𠀀", "$", "\u0301"], ["ȿ", "🙂", ".", "_", " "])
    end

    check(~S"\p{Cn}", ["ȿ", "🙂", "\u{10FFFF}"], ["Ƞ", "𠀀", "\u{10FFFD}"])
    check(~S"\p{Co}", ["\uE000", "\u{10FFFD}"], ["\u{10FFFE}", "A"])
    check(~S"\p{Sm}", ["⌈", "⌉"], ["a"])
    check(~S"[\p{N}-[\d]]", ["²"], ["1", "፩"])
    check(~S"[\d-[\p{Nd}]]", [], ["፱", "1", "௦"])
  end

  test "compiled schemas keep their own lexical mode across validation calls" do
    source = ~S"""
    <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">
      <xs:element name="n"><xs:simpleType><xs:restriction base="xs:string">
        <xs:pattern value="\d"/>
      </xs:restriction></xs:simpleType></xs:element>
    </xs:schema>
    """

    assert {:ok, legacy} = Schema.xml_schema(source, lexical_mode: :legacy)
    assert {:ok, standard} = Schema.xml_schema(source)
    assert :ok = Formata.validate("<n>௦</n>", standard)
    assert :ok = Formata.validate("<n>፩</n>", legacy)
    assert {:error, [%{code: :pattern}]} = Formata.validate("<n>௦</n>", legacy)
    assert {:error, [%{code: :pattern}]} = Formata.validate("<n>፩</n>", standard)
  end

  defp check(source, positives, negatives) do
    assert {:ok, pattern} = Pattern.compile(source, :legacy)
    assert {^pattern, []} = Code.eval_quoted(Macro.escape(pattern))
    for s <- positives, do: assert(Pattern.matches?(pattern, s) == true, inspect({source, s}))
    for s <- negatives, do: assert(Pattern.matches?(pattern, s) == false, inspect({source, s}))
  end
end
