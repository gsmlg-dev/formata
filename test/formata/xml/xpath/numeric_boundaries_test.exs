defmodule Formata.XML.XPath.NumericBoundariesTest do
  use ExUnit.Case, async: true

  alias Formata.XML
  alias Formata.XML.XPath
  alias Formata.XML.XPath.Values

  setup do
    {:ok, doc} = XML.decode("<r/>")
    %{doc: doc}
  end

  test "integer bindings, decimal literals and node values round to the same binary64 number" do
    {:ok, query} = XPath.compile("$n = number(/r) and string($n) = $expected")

    # Between 2^e and 2^(e+1), adjacent doubles are 2^(e-52) apart.
    # An exact midpoint rounds to the even neighbour. One low bit beyond
    # the midpoint must still affect rounding, even for a very large integer.
    for e <- [54, 106, 256, 512, 1023],
        base = Integer.pow(2, e),
        half = Integer.pow(2, e - 53),
        {delta, rounded} <- [{half - 1, 0}, {half, 0}, {half + 1, 2 * half}, {3 * half, 4 * half}],
        sign <- [-1, 1] do
      n = sign * (base + delta)
      expected = sign * (base + rounded)
      text = Integer.to_string(expected)
      {:ok, doc} = XML.decode("<r>#{n}</r>")
      assert {:ok, true} = XML.xpath(doc, query, variables: %{"n" => n, "expected" => text})
      assert {:ok, ^text} = XML.xpath(doc, "string(#{n})")
      assert is_float(Values.number(n))
      assert trunc(Values.number(n)) == expected
    end
  end

  test "integer overflow starts at the midpoint above the largest finite value", %{doc: doc} do
    threshold = Integer.pow(2, 1024) - Integer.pow(2, 970)
    largest = 1.7976931348623157e308

    for {value, expected} <- [
          {threshold - 1, largest},
          {1 - threshold, -largest},
          {threshold, :infinity},
          {-threshold, :negative_infinity},
          {Integer.pow(2, 100_000), :infinity}
        ] do
      assert {:ok, ^expected} = XML.xpath(doc, "$n", variables: %{"n" => value})
      assert Values.number(value) === expected
    end
  end

  test "arithmetic keeps signed zero through underflow, rounding and truncated remainder", %{
    doc: doc
  } do
    vars = %{"tiny" => 5.0e-324}

    for expr <- ["-$tiny div 2", "-$tiny * 0.5", "round(-0.5)", "ceiling(-$tiny)", "-4 mod 2"] do
      assert {:ok, :negative_infinity} = XML.xpath(doc, "1 div (#{expr})", variables: vars)
      assert {:ok, "0"} = XML.xpath(doc, "string(#{expr})", variables: vars)
    end

    assert {:ok, -1.0} = XML.xpath(doc, "round(-0.5000000000000001)")
    assert {:ok, +0.0} = XML.xpath(doc, "round(0.49999999999999994)")
    assert {:ok, 1.0} = XML.xpath(doc, "round(0.5)")
    assert {:ok, :nan} = XML.xpath(doc, "(1 div 0) mod 2")
  end
end
