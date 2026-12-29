defmodule Formata.XML.XPath.ValuesTest do
  use ExUnit.Case, async: true

  alias Formata.XML.XPath.Values

  defp call(name, args), do: Values.call(name, args, 1_024)

  test "number accepts XPath decimal syntax and XML space only" do
    for {input, expected} <- [
          {"-0", -0.0},
          {"  \t-001.250\r\n", -1.25},
          {".25", 0.25},
          {"-.25", -0.25},
          {"2.", 2.0},
          {true, 1.0},
          {false, 0.0}
        ] do
      assert call("number", [input]) === expected
    end

    for input <- ["", " ", ".", "-", "-.", "- 1", "+1", "1e3", "1 2", "1.2.3", "١", "\u00a01"] do
      assert Values.number(input) == :nan
    end
  end

  test "bounded conversion preserves subnormal rounding and still checks the full input" do
    zeros = String.duplicate("0", 100_000)
    assert Values.number("1" <> zeros) == :infinity
    assert Values.number("-1" <> zeros) == :negative_infinity
    assert Values.number("1" <> zeros <> "x") == :nan
    assert Values.number(zeros <> "1.5") == 1.5
    assert Values.number("-0." <> zeros <> "1") === -0.0

    # Half the least positive binary64 value rounds to the even neighbor.
    fraction = Integer.pow(5, 1075) |> Integer.to_string() |> String.pad_leading(1075, "0")
    assert Values.number("0." <> fraction) === 0.0
    assert Values.number("0." <> fraction <> zeros <> "1") == 5.0e-324
  end

  test "decimal output distinguishes nearby doubles and never uses an exponent" do
    assert call("string", [-0.0]) == "0"
    assert call("string", [:nan]) == "NaN"
    assert call("string", [:negative_infinity]) == "-Infinity"
    assert call("string", [:infinity]) == "Infinity"
    assert call("string", [1.0e20]) == "100000000000000000000"
    assert call("string", [-1.25e-10]) == "-0.000000000125"

    for x <- [5.0e-324, 1.0e-12, 1.0000000000000002, 42.5, -3.0, 1.7976931348623157e308] do
      plain = Values.string(x)
      refute String.contains?(plain, "e")
      assert Values.number(plain) == x
    end
  end

  test "XPath scalar equality uses boolean then numeric then string precedence" do
    assert Values.compare("=", "false", true)
    assert Values.compare("=", :nan, false)
    assert Values.compare("=", -0.0, 0.0)
    assert Values.compare("=", 7.0, "007")
    assert Values.compare("!=", "7", "007")
    assert Values.compare("!=", :nan, :nan)
    assert Values.compare(">", "15", "3")
    assert Values.compare("<", false, "2")
    assert Values.compare("<=", :negative_infinity, :negative_infinity)
    assert Values.compare(">=", :infinity, :infinity)
    assert Values.compare(">", -12.0, :negative_infinity)
    refute Values.compare("<", :infinity, :infinity)

    for op <- ~w(= < > <= >=) do
      refute Values.compare(op, :nan, :infinity)
      refute Values.compare(op, 1.0, "Σ")
    end
  end

  test "IEEE arithmetic handles signed zero, undefined values, and overflowing results" do
    assert Values.arithmetic("div", 1.0, -0.0) == :negative_infinity
    assert Values.arithmetic("div", -1.0, -0.0) == :infinity
    assert Values.arithmetic("div", 1.0, :negative_infinity) === -0.0
    assert Values.arithmetic("div", 0.0, 0.0) == :nan
    assert Values.arithmetic("div", :infinity, :infinity) == :nan
    assert Values.arithmetic("mod", 7.25, -2.5) == 2.25
    assert Values.arithmetic("mod", -7.25, 2.5) == -2.25
    assert Values.arithmetic("mod", 1.0, 0.0) == :nan
    assert Values.arithmetic("mod", -4.0, :infinity) == -4.0
    assert Values.arithmetic("+", :infinity, :negative_infinity) == :nan
    assert Values.arithmetic("-", :infinity, :infinity) == :nan
    assert Values.arithmetic("*", :infinity, 0.0) == :nan
    assert Values.arithmetic("+", 1.0e308, 1.0e308) == :infinity
    assert Values.arithmetic("*", 1.0e308, -2.0) == :negative_infinity
    assert Values.arithmetic("div", -3.0, 5.0e-324) == :negative_infinity
    assert Values.negate(:infinity) == :negative_infinity
    assert Values.negate(0.0) === -0.0
  end

  test "round breaks ties toward positive infinity and preserves negative zero" do
    assert call("round", [-0.5]) === -0.0
    assert call("round", [-0.25]) === -0.0
    assert call("round", [-1.5]) === -1.0
    assert call("round", [0.49999999999999994]) === 0.0
    assert call("round", [1.5]) === 2.0
    assert call("floor", ["-2.1"]) === -3.0
    assert call("ceiling", [-0.1]) === -0.0

    for name <- ~w(floor round ceiling), n <- [-0.0, :nan, :infinity, :negative_infinity] do
      assert call(name, [n]) === n
    end
  end

  test "substring compares character positions to independently rounded bounds" do
    for {bounds, expected} <- [
          {[1.5, 2.6], "234"},
          {[0.0, 3.0], "12"},
          {[-1.5, 3.0], "1"},
          {[:negative_infinity], "12345"},
          {[-42.0, :infinity], "12345"},
          {[:negative_infinity, :infinity], ""},
          {[:infinity], ""},
          {[:nan, 2.0], ""},
          {[1.0, :nan], ""},
          {[2.0, -1.0], ""},
          {[1.0e308], ""}
        ] do
      assert call("substring", ["12345" | bounds]) == expected
    end
  end

  test "string operations use Unicode code points and XML whitespace" do
    assert call("string-length", ["a\u0301😀"]) == 3.0
    assert call("substring", ["a\u0301😀z", 2.0, 2.0]) == "\u0301😀"
    assert call("normalize-space", ["\t  雪\u00A0 \n\rx \t"]) == "雪\u00A0 x"
    assert call("normalize-space", ["\t\t  \n"]) == ""
    assert call("translate", ["xyx😀?", "xx😀y", "a!雪"]) == "aa雪?"
    assert call("translate", ["a\u0301b", "\u0301b", ""]) == "a"
    assert call("contains", ["", ""])
    assert call("starts-with", ["x", ""])
    assert call("substring-before", ["火😀雪😀", "😀"]) == "火"
    assert call("substring-after", ["火😀雪😀", "😀"]) == "雪😀"
    assert call("substring-before", ["京都", ""]) == ""
    assert call("substring-after", ["京都", ""]) == "京都"
    assert call("substring-after", ["京都", "x"]) == ""
    assert call("concat", [true, ":", 1.0, false]) == "true:1false"
  end

  test "boolean and not use XPath truth values" do
    assert call("true", [])
    refute call("false", [])
    for input <- [0.0, -0.0, :nan, "", false], do: assert(call("not", [input]))

    for input <- [1.0, :infinity, :negative_infinity, "0", true],
        do: assert(call("boolean", [input]))
  end

  test "byte limits apply to generated strings, including multibyte expansions" do
    for {name, args} <- [
          {"translate", ["a", "a", "😀"]},
          {"normalize-space", [" a \t b c "]},
          {"concat", ["x", "雪"]},
          {"string", [true]},
          {"substring", ["abcdef", 2.0]}
        ] do
      assert {:xpath_error, :limit_exceeded, _, %{max: 3, actual: n, limit: :max_string_bytes}} =
               catch_throw(Values.call(name, args, 3))

      assert n > 3
    end

    assert Values.call("concat", ["x", "雪"], 4) == "x雪"
  end
end
