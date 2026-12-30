defmodule Formata.Schema.XMLSchema.SimpleTest do
  use ExUnit.Case, async: true

  alias Formata.Schema.XMLSchema.Simple

  defp type(name) do
    assert {:ok, type} = Simple.builtin(name)
    type
  end

  defp restriction(type, facets) do
    assert {:ok, result} = Simple.restrict(type, facets)
    result
  end

  defp accepts(type, good, bad) do
    for input <- good do
      assert {:ok, _} = Simple.parse(type, input),
             "expected #{inspect(input)} to pass #{type.name}"
    end

    for input <- bad do
      assert {:error, _, _} = Simple.parse(type, input),
             "expected #{inspect(input)} to fail #{type.name}"
    end
  end

  test "name value types use the character classes referenced by XSD 1.0" do
    accepts(type("Name"), ["a:b", "雪", "a۰"], ["€", "🙂", "۰", "００"])
    accepts(type("NCName"), ["雪", "a۰"], ["a:b", "€", "🙂"])
    accepts(type("NMTOKEN"), ["۰", "a:b", "-"], ["€", "🙂"])
    accepts(type("NMTOKENS"), ["雪 a۰ -"], ["a €", "🙂"])
  end

  test "string whitespace, XML names and language" do
    value = " \ra\t \nb\u00a0c "
    assert {:ok, ^value} = Simple.parse(type("string"), value)
    assert {:ok, "  a   b\u00a0c "} = Simple.parse(type("normalizedString"), value)
    assert {:ok, "a b\u00a0c"} = Simple.parse(type("token"), value)
    accepts(type("language"), ~w(en-US zh-Hant-CN i-xx ab-123), ~w(1-zh en__US en-123456789))
    accepts(type("Name"), ~w(a _:n 雪 a:b:c), ["", "1a", "a b"])
    accepts(type("NCName"), ~w(id é2 _x), ["", ":n", "a:b", "1x"])
    accepts(type("NMTOKEN"), ~w(12 x:y -a), ["", "x y", "a/b"])
    accepts(type("NMTOKENS"), ["12 a:b", "a\tb"], ["", " \t ", "x y?"])
    assert :error = Simple.builtin("wrong")
  end

  test "length counts code points after normalization, never graphemes or bytes" do
    two = restriction(type("string"), [{"length", "2"}])
    accepts(two, ["e\u0301", "雪🙂"], ["é", "🙂", "abc"])
    collapsed = restriction(type("string"), [{"whiteSpace", "collapse"}, {"length", "3"}])
    accepts(collapsed, ["  a \nb   "], [" a "])
    bounded = restriction(type("token"), [{"minLength", "1"}, {"maxLength", "3"}])
    accepts(bounded, ["Hi", "雪", " a b "], ["", "abcd"])
  end

  test "boolean and anyURI use their own lexical grammars" do
    accepts(type("boolean"), ["0", "false", "true", "1", " \ttrue "], [
      "",
      "TRUE",
      "False",
      "-0",
      "yes"
    ])

    assert Simple.parse(type("boolean"), "true") == Simple.parse(type("boolean"), "1")

    accepts(type("anyURI"), ["", "../image", "https://example.org/a%20b", "urn:example", "雪 x"], [
      "%zz",
      "//",
      "scheme:",
      "123scheme:here",
      "http://[",
      "a#b#c"
    ])
  end

  test "a length may restate an inherited minimum or maximum without changing its value" do
    for name <- ["IDREFS", "NMTOKENS", "ENTITIES"] do
      list = restriction(type(name), [{"length", "2"}, {"minLength", "01"}])
      accepts(list, ["one two"], ["", "one", "one two three"])

      assert {:error, :invalid_facet, _} =
               Simple.restrict(type(name), [{"length", "2"}, {"minLength", "2"}])
    end

    base = restriction(type("string"), [{"maxLength", "5"}])
    exact = restriction(base, [{"length", "3"}, {"maxLength", "5"}])
    accepts(exact, ["abc"], ["ab", "abcd"])
    assert {:error, :invalid_facet, _} = Simple.restrict(exact, [{"maxLength", "4"}])
    assert {:error, :invalid_facet, _} = Simple.restrict(exact, [{"minLength", "1"}])
    assert {:error, :invalid_facet, _} = Simple.restrict(base, [{"length", "6"}])
  end

  test "binary length means octets and base64 pad bits must be zero" do
    hex = restriction(type("hexBinary"), [{"length", "2"}])
    accepts(hex, ["abCD", " 00Ff "], ["", "0", "0a", "ZZFF", "00 11"])
    encoded = restriction(type("base64Binary"), [{"maxLength", "2"}])
    accepts(encoded, ["", "YWI=", "A A=\n="], ["Zm9v", "A", "A~A==", "AZ==", "Yn9=", "a==="])
    assert Simple.parse(type("hexBinary"), "af") == Simple.parse(type("hexBinary"), "AF")
  end

  test "integer families enforce both inclusive endpoints exactly" do
    for {name, bits, signed} <- [
          {"byte", 8, true},
          {"short", 16, true},
          {"int", 32, true},
          {"long", 64, true},
          {"unsignedByte", 8, false},
          {"unsignedShort", 16, false},
          {"unsignedInt", 32, false},
          {"unsignedLong", 64, false}
        ] do
      n = Integer.pow(2, if(signed, do: bits - 1, else: bits))
      lo = if signed, do: -n, else: 0

      accepts(type(name), [to_string(lo), to_string(n - 1), "+0", "-0"], [
        to_string(lo - 1),
        to_string(n),
        "1.0",
        "3e1"
      ])
    end

    accepts(type("positiveInteger"), ["+001", "1"], ["-0", "0", "-1"])
    accepts(type("negativeInteger"), ["-0001"], ["-0", "0", "1"])
    accepts(type("nonPositiveInteger"), ["-0", "-1"], ["1"])
    accepts(type("nonNegativeInteger"), ["-0", "1"], ["-1"])
  end

  test "decimal range and equality preserve every significant place" do
    decimal = type("decimal")

    accepts(decimal, ["+.1", ".10", "1.", "-0.01"], [
      ".",
      "+",
      "1.2.3",
      "0e1",
      "1_000",
      "1 2",
      "NaN"
    ])

    assert Simple.parse(decimal, "+00.100") == Simple.parse(decimal, ".1")
    assert Simple.parse(decimal, "-0.000") == Simple.parse(decimal, "0.")
    upper = "9007199254740993.00000000000000001"
    range = restriction(decimal, [{"minExclusive", "-9.9"}, {"maxInclusive", upper}])
    accepts(range, [upper, "9007199254740993", "-9.899"], [upper <> "1", "-10", "-9.90"])
    fixed = restriction(range, [{"enumeration", upper}, {"enumeration", "2.0"}])
    accepts(fixed, [upper <> "0", "+02."], [upper <> "1", "9007199254740993", "0"])
    long = String.duplicate("9", 20_000)
    accepts(restriction(decimal, [{"minExclusive", long}]), [long <> "0"], [long])
  end

  test "digits constrain canonical values, including leading fractional zeroes" do
    money = restriction(type("decimal"), [{"totalDigits", "4"}, {"fractionDigits", "2"}])
    accepts(money, ["0", "-0012.300", "0000.01", "1000", "9999.000"], ["100.01", "10000", ".001"])
    tiny = restriction(type("decimal"), [{"totalDigits", "2"}])
    accepts(tiny, [".01", "+99.0000"], [".001", "100"])
  end

  test "IEEE lexical forms, precision and non-finite values" do
    for kind <- ["float", "double"] do
      t = type(kind)

      accepts(t, ["INF", "-INF", "NaN", "1.e+2", "-.1E-3", "1e9999"], [
        "nan",
        "+INF",
        "1e",
        "1e+",
        "1.0.2",
        "--1"
      ])

      assert Simple.parse(t, "1e900") == Simple.parse(t, "INF")
      assert Simple.parse(t, "-1e-700") == Simple.parse(t, "0")

      accepts(restriction(t, [{"minExclusive", "-INF"}, {"maxInclusive", "3"}]), ["3e0", "-3"], [
        "-INF",
        "NaN",
        "INF"
      ])
    end

    assert Simple.parse(type("float"), "16777217") == Simple.parse(type("float"), "16777216")
    refute Simple.parse(type("double"), "16777217") == Simple.parse(type("double"), "16777216")
  end

  test "floating point rounds once, to nearest with even tie breaking" do
    float = type("float")
    midpoint = "1.000000059604644775390625"
    assert Simple.parse(float, midpoint) == Simple.parse(float, "1")
    refute Simple.parse(float, midpoint <> "1") == Simple.parse(float, "1")
    assert Simple.parse(float, "1e-46") == Simple.parse(float, "0")
    refute Simple.parse(float, "1e-45") == Simple.parse(float, "0")
    assert Simple.parse(float, "3.4028236E38") == Simple.parse(float, "INF")
    refute Simple.parse(float, "3.4028235E38") == Simple.parse(float, "INF")
    double = type("double")
    assert Simple.parse(double, "2.47e-324") == Simple.parse(double, "0")
    refute Simple.parse(double, "2.48e-324") == Simple.parse(double, "0")
    assert Simple.parse(double, "-1E+9999999999999999999") == Simple.parse(double, "-INF")

    assert Simple.parse(double, "1" <> String.duplicate("0", 4000) <> "e-4000") ==
             Simple.parse(double, "1")
  end

  test "durations compare across four calendar anchors and preserve fractional seconds" do
    t = type("duration")

    accepts(t, ["P0D", "P1Y2M3DT4H5M6.7S", "-P2M", "PT1M"], [
      "P",
      "PT",
      "P1DT",
      "PT.5S",
      "PT1.S",
      "+P1Y",
      "P-1D",
      "P2D1M"
    ])

    assert Simple.parse(t, "P1Y") == Simple.parse(t, "P12M")
    assert Simple.parse(t, "P1D") == Simple.parse(t, "PT1440M")
    assert Simple.parse(t, "-PT0.5S") == Simple.parse(t, "-PT0.500S")
    assert Simple.parse(t, "-P0D") == Simple.parse(t, "PT0S")
    more = restriction(t, [{"minInclusive", "P1M"}])
    accepts(more, ["P1M", "P32D", "P1Y"], ["P27D", "P28D", "P30D", "P31D"])
    earlier = restriction(t, [{"maxExclusive", "-PT1.10S"}])
    accepts(earlier, ["-PT1.11S", "-PT2S"], ["-PT1.1S", "-PT1.01S", "PT0S"])
    assert {:error, :limit_exceeded, _} = Simple.parse(t, "P1234567890123456789Y")
  end

  test "calendar lexical forms validate the Gregorian date, clock and timezone" do
    accepts(type("date"), ["2000-02-29", "12000-02-29Z", "-0001-01-01+14:00"], [
      "0000-01-01",
      "1900-02-29",
      "2024-04-31",
      "2024-01-01+14:01",
      "02024-01-01",
      "2024-1-01"
    ])

    accepts(type("time"), ["24:00:00.000", "12:34:56.123456789Z"], [
      "00:00",
      "23:59:60",
      "24:00:00.1",
      "23:59:59-00:60"
    ])

    accepts(type("gYear"), ["2025Z", "-0001"], ["0000", "25"])
    accepts(type("gMonth"), ["--12-03:00"], ["--00", "--13", "--01--"])
    accepts(type("gDay"), ["---31"], ["---32", "---00"])
    accepts(type("gYearMonth"), ["2024-06"], ["-2024-00", "2024-06-01"])
    accepts(type("gMonthDay"), ["--02-29"], ["--02-30", "--11-31"])
  end

  test "calendar order uses offsets and treats uncertain comparisons as unordered" do
    time = type("dateTime")
    z = "2024-03-01T00:00:00Z"
    assert Simple.parse(time, z) == Simple.parse(time, "2024-02-29T24:00:00Z")
    assert Simple.parse(time, z) == Simple.parse(time, "2024-02-29T23:00:00-01:00")

    assert Simple.parse(time, "-0001-12-31T24:00:00Z") ==
             Simple.parse(time, "0001-01-01T00:00:00Z")

    threshold = restriction(time, [{"minInclusive", z}])

    accepts(threshold, [z, "2024-03-01T14:00:00.000000001"], [
      "2024-03-01T01:00:00",
      "2024-03-01T00:00:01+02:00"
    ])

    accepts(
      restriction(type("date"), [{"enumeration", "2002-10-10+13:00"}]),
      ["2002-10-09-11:00"],
      ["2002-10-10"]
    )
  end

  test "derived restrictions cannot weaken an earlier facet or combine incompatible facets" do
    for {name, facets} <- [
          {"string", [{"minInclusive", "2"}]},
          {"string", [{"length", "2"}, {"minLength", "1"}]},
          {"string", [{"minLength", "3"}, {"maxLength", "2"}]},
          {"boolean", [{"enumeration", "true"}]},
          {"normalizedString", [{"whiteSpace", "preserve"}]},
          {"token", [{"whiteSpace", "replace"}]},
          {"decimal", [{"totalDigits", "0"}]},
          {"decimal", [{"totalDigits", "2"}, {"fractionDigits", "3"}]},
          {"int", [{"fractionDigits", "1"}]},
          {"int", [{"minInclusive", "5"}, {"minExclusive", "6"}]},
          {"int", [{"minInclusive", "3"}, {"minInclusive", "3"}]},
          {"int", [{"minExclusive", "3"}, {"maxInclusive", "3"}]},
          {"byte", [{"enumeration", "128"}]}
        ] do
      assert {:error, :invalid_facet, _} = Simple.restrict(type(name), facets)
    end

    parent = restriction(type("int"), [{"minExclusive", "1"}])
    assert {:ok, _} = Simple.restrict(parent, [{"minExclusive", "1"}])
    assert {:error, :invalid_facet, _} = Simple.restrict(parent, [{"minInclusive", "1"}])
    assert {:error, :unsupported_facet, _} = Simple.restrict(parent, [{"other", "1"}])

    assert {:error, :invalid_facet, _} =
             Simple.restrict(restriction(type("string"), [{"minLength", "2"}]), [
               {"minLength", "1"}
             ])
  end

  test "patterns are alternatives in one restriction and conjunctive across derivations" do
    root = restriction(type("token"), [{"pattern", "A[0-9]+"}, {"pattern", "B[0-9]+"}])
    leaf = restriction(root, [{"pattern", ".[12]"}])
    accepts(leaf, [" A2 ", "B1"], ["C1", "C9", "A3", "BA2"])
    assert {:error, :invalid_pattern, _} = Simple.restrict(root, [{"pattern", "["}])
  end

  test "anySimpleType is a legal XSD 1.0 union member but cannot supply atomic list items" do
    any = type("anySimpleType")
    assert {:ok, "  x  "} = Simple.parse(any, "  x  ")
    assert {:error, :invalid_type, _} = Simple.restrict(any, [])
    assert {:error, :invalid_type, _} = Simple.list(any)
    assert {:ok, union} = Simple.union([type("int"), any])
    assert Simple.parse(union, "001") == Simple.parse(type("int"), "1")
    assert {:ok, "  x  "} = Simple.parse(union, "  x  ")
    assert {:error, :invalid_type, _} = Simple.list(union)
    assert {:ok, nested} = Simple.union([type("boolean"), union])
    assert {:error, :invalid_type, _} = Simple.list(nested)
  end

  test "list lengths use item count and union members are tried in declaration order" do
    assert {:ok, union} = Simple.union([type("int"), type("boolean")])
    assert Simple.parse(union, "1") == Simple.parse(type("int"), "1")
    assert {:ok, list} = Simple.list(union)
    accepts(list, ["", "1 true -03 false"], ["1.0", "a", "1,2"])
    exact = restriction(list, [{"length", "2"}, {"enumeration", "1 false"}])
    accepts(exact, ["01\tfalse", " 1   false "], ["1 0", "1", "1 false false"])
    assert {:ok, nested} = Simple.union([list, type("NCName")])
    assert {:error, :invalid_type, _} = Simple.list(nested)
    assert {:error, :invalid_type, _} = Simple.list(list)
    assert {:error, :invalid_type, _} = Simple.union([])
  end

  test "work bounds also apply to repeated references and failed alternatives" do
    int = type("int")
    assert {:error, :limit_exceeded, _} = Simple.union(List.duplicate(int, 256))
    assert {:ok, list} = Simple.list(int)
    assert {:error, :limit_exceeded, _} = Simple.parse(list, String.duplicate("1 ", 65_537))
    assert {:ok, union} = Simple.union([type("date"), type("string")])
    assert {:error, :limit_exceeded, _} = Simple.parse(union, "1234567890123456789-01-01")

    assert {:error, :limit_exceeded, _} =
             Simple.parse(type("double"), String.duplicate("9", 4097))

    assert {:error, :limit_exceeded, _} =
             Simple.parse(type("anyURI"), String.duplicate("x", 65_537))
  end

  test "time zone offsets preserve the ordering across UTC midnight" do
    time = type("time")
    assert Simple.parse(time, "24:00:00") == Simple.parse(time, "00:00:00")
    assert Simple.parse(time, "22:00:00Z") == Simple.parse(time, "12:00:00-10:00")
    max = restriction(time, [{"maxInclusive", "12:00:00-10:00"}])
    accepts(max, ["12:00:00-09:00", "22:00:00Z"], ["12:00:00-14:00"])

    assert {:error, :invalid_facet, _} =
             Simple.restrict(max, [{"maxInclusive", "12:00:00-14:00"}])

    min = restriction(time, [{"minInclusive", "00:00:00Z"}])
    accepts(min, ["00:00:00Z", "02:00:00+01:00"], ["00:30:00+01:00"])
  end
end
