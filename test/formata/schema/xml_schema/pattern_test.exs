defmodule Formata.Schema.XMLSchema.PatternTest do
  use ExUnit.Case, async: true

  alias Formata.Schema.XMLSchema.Pattern

  test "full-string matching, empty branches and literal anchors" do
    check("", [""], ["a"])
    check("abc|", ["", "abc"], ["a", "abc\n", "xabc", "abcx"])
    check("^abc$", ["^abc$"], ["abc", "abc$"])
    check("a(b|bc)?d", ["ad", "abd", "abcd"], ["a", "ab", "acbd"])
    check("x.y", ["x\ty", "x界y", "x🙂y"], ["x\ry", "x\ny", "xe\u0301y"])
    check(~S"\(\)\.\[\]\|\+\?\*\{\}\^\-\\", ["().[]|+?*{}^-\\"], [""])
  end

  test "counted repetition counts codepoints and complete groups" do
    check("(a|bc){2,3}", ["aa", "bca", "abcbc", "bcbcbc"], ["", "bc", "ab", "aaaa"])
    check("界{2,}", ["界界", "界界界"], ["界", ""])
    check("[0-9]{2}-[A-Z]{3}", ["42-ABC"], ["4-ABC", "42-Abc", "42-ABCD"])
    check("a{0}b{0,0}c{01}", ["c"], ["bc", "cc"])
  end

  test "ambiguous repetition and loops over empty strings remain bounded" do
    check("((a?|)*)*b", ["b", "aab"], ["", "aaa"])
    check("()+", [""], ["x"])
    long = String.duplicate("a", 2000)
    check("(a|aa)+b", [long <> "b"], [long])
  end

  test "character class ranges, negation and nested subtraction" do
    check("[a-z-[aeiou]]+", ["bcd", "xyz"], ["a", "abc", "A"])
    check("[^a-[bc]]", ["d", "🙂"], ["a", "b", "c"])
    check("[0-9-[0-6-[24]]]", ["2", "4", "7", "9"], ["0", "1", "5"])
    check(~S"[\i-[:]][\c-[:]]*", ["_a-9.文", "雪"], [":x", "a:b", "9a"])
    check("[-.a-c^]", ["-", ".", "a", "b", "c", "^"], ["e", "\n"])
    check(~S"[\[\]\\\-]+", ["[]\\-"], ["a"])
    check(~S"[\t-\r]", ["\t", "\r", "\n"], [" "])
  end

  test "XML name, whitespace, digit and word classes and complements" do
    check(~S"\i\c*", ["A", ":ns", "_id.4", "文-1", "A۰"], ["1", "-x", " a", "۰", "００", "€", "🙂"])
    check(~S"\I\C", ["3!"], ["x!", "33", "a0"])
    check(~S"\s+\S", [" \t\n\rX", "\t\u00A0"], ["", " x ", "\u00A0a"])
    check(~S"\d+\D", ["1١９A"], ["１２", "1١9"])
    check(~S"\w+\W", ["a9$_", "文🙂.", "\u0301 "], ["aa", "_!", "a_?"])
  end

  test "Unicode general categories classify a single codepoint" do
    check(~S"\p{Lu}\p{Ll}\P{L}", ["Äü.", "Aç7"], ["aa.", "AÜ.", "AaB"])
    check(~S"[\p{L}\p{Nd}]+", ["名称１２", "abc123"], ["$", "a-1", "3.14"])
    check(~S"\p{P}\p{Z}\p{M}\p{S}\p{C}", ["_ \u0301$\t"], ["_ \u0301$A"])
    assert {:error, :unsupported_pattern, _} = Pattern.compile(~S"\p{IsGreek}")
  end

  test "compiled category expressions can be embedded in module attributes" do
    assert {:ok, pattern} = Pattern.compile(~S"\p{Lu}\p{L}*")
    assert {^pattern, []} = Code.eval_quoted(Macro.escape(pattern))
  end

  test "ill-formed syntax and non-XSD regex syntax fail during compilation" do
    for source <- [
          "(",
          ")",
          "]",
          "[]",
          "[^]",
          "[a",
          "[[]",
          "[z-a]",
          "[a-[b]c]",
          "[a--b]",
          "\\",
          "x}",
          "{1}",
          "*",
          "a{,2}",
          "a{1",
          "a{3,2}",
          "a{0, 1}",
          "a{0,2,3}",
          ~S"\b",
          ~S"(a)\1",
          ~S"\p{X}",
          ~S"\p{Cs}",
          ~S"\P{",
          ~S"[a-\w]",
          "(?=a)",
          "(?:a)",
          "(?i)x",
          "a*?",
          "a++",
          <<0>>,
          <<0xFF>>
        ] do
      assert {:error, :invalid_pattern, _} = Pattern.compile(source), inspect(source)
    end
  end

  test "compilation rejects excessive size, nesting and expansion before emitting states" do
    for source <- [
          String.duplicate("x", 4097),
          String.duplicate("(", 33) <> String.duplicate(")", 33),
          String.duplicate("[a-", 32) <> "[z]" <> String.duplicate("]", 32),
          "a{99999999999999999999999999}",
          "((a|b){100}){100}",
          "((){200}){200}",
          "[abcdefghij]{1000}"
        ] do
      assert {:error, :limit_exceeded, _} = Pattern.compile(source)
    end
  end

  test "runtime work exhaustion is distinct from a mismatch" do
    source = "[" <> String.duplicate("a", 2000) <> "]*"
    assert {:ok, p} = Pattern.compile(source)
    assert {:error, :pattern, _} = Pattern.check(p, "b")
    assert {:error, :limit_exceeded, _} = Pattern.check(p, String.duplicate("a", 1001))
  end

  defp check(source, good, bad) do
    assert {:ok, pattern} = Pattern.compile(source)
    for text <- good, do: assert(Pattern.matches?(pattern, text) == true, inspect({source, text}))
    for text <- bad, do: assert(Pattern.matches?(pattern, text) == false, inspect({source, text}))
  end
end
