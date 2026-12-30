defmodule Formata.XML.XPath.ParserTest do
  use ExUnit.Case, async: true

  alias Formata.Error
  alias Formata.XML.XPath.Parser

  @anywhere {:descendant_or_self, :node, []}
  @p %{"p" => "urn:p", "前" => "urn:例"}
  defp parse(source, max_depth \\ 32), do: Parser.parse(source, @p, max_depth)

  test "absolute and relative paths expand abbreviations, QNames and wildcards" do
    assert {:ok, {:path, :root, []}} = parse("/")
    assert {:ok, {:path, :context, [{:self, :node, []}, {:parent, :node, []}]}} = parse("./..")

    assert {:ok,
            {:path, :root,
             [
               {:child, {:name, nil, "r"}, []},
               @anywhere,
               {:child, {:name, "urn:例", "本"}, []},
               {:attribute, {:name, "urn:p", :any}, []}
             ]}} = parse("/r//前:本/@p:*")

    assert {:ok,
            {:path, :context,
             [
               {:ancestor_or_self, {:name, "urn:p", "book"}, []},
               {:following_sibling, :any, []},
               {:attribute, :any, []}
             ]}} = parse("ancestor-or-self :: p:book / following-sibling::* / @*")
  end

  test "node types are distinct from element names and built-in functions" do
    for {source, test} <- [
          {"text()", :text},
          {"node( )", :node},
          {"comment()", :comment},
          {"processing-instruction()", :processing_instruction},
          {"processing-instruction ( 'xml-stylesheet' )",
           {:processing_instruction, "xml-stylesheet"}},
          {"count", {:name, nil, "count"}},
          {"text", {:name, nil, "text"}}
        ] do
      assert {:ok, {:path, :context, [{:child, ^test, []}]}} = parse(source)
    end
  end

  test "namespace is an axis only when followed by :: and has normal name tests" do
    assert {:ok,
            {:path, :context,
             [{:child, {:name, nil, "namespace"}, []}, {:namespace, :any, [1.0]}]}} =
             parse("namespace/namespace :: *[1]")

    assert {:ok, {:path, :context, [{:namespace, {:name, nil, "p"}, []}]}} =
             parse("namespace::p")

    assert {:ok, {:path, :context, [{:namespace, :node, []}]}} = parse("namespace::node()")
  end

  test "variable references bind expanded names and participate in filters and paths" do
    assert {:ok, {:var, {nil, "node"}}} = parse("$node", 0)
    assert {:ok, {:var, {"urn:例", "条目"}}} = parse("$前:条目")

    assert {:ok,
            {:path, {:filter, {:var, {"urn:p", "items"}}, [{:var, {nil, "position"}}]},
             [@anywhere, {:attribute, :any, []}]}} = parse("$p:items[$position]//@*")

    assert {:ok, {:binary, "*", {:var, {nil, "div"}}, {:var, {nil, "or"}}}} =
             parse("$div*$or")

    assert {:ok, {:call, "id", [{:var, {nil, "keys"}}]}} = parse("id($keys)")

    assert {:ok, {:path, {:call, "id", ["a b"]}, [{:child, :text, []}]}} =
             parse("id('a b')/text()")
  end

  test "the dollar sign and QName form a single token, including in error locations" do
    for source <- [
          "$",
          "$ x",
          "$\ta",
          "$1",
          "$*",
          "$p:*",
          "$p:",
          "$p::a",
          "$p :a",
          "$x()",
          "$@x",
          "$a:$b",
          "$a:b:c",
          "$$name",
          "a/$x",
          "@$x",
          "$x $y"
        ] do
      assert {:error, [%Error{kind: :parse, code: :syntax}]} = parse(source), inspect(source)
    end

    assert {:error,
            [
              %Error{
                code: :unbound_prefix,
                details: %{prefix: "missing"},
                location: %{line: 2, column: 3, offset: 7}
              }
            ]} = parse("雪[\n  $missing:x]")

    assert {:error, [%Error{code: :invalid_character, location: %{offset: 1}}]} =
             parse(<<"$", 255>>)
  end

  test "step predicates and filters keep context, ordering and grouping" do
    assert {:ok,
            {:path, :root,
             [
               @anywhere,
               {:child, {:name, nil, "x"},
                [
                  {:binary, "=", {:path, :context, [{:attribute, {:name, nil, "a"}, []}]}, "b"},
                  {:call, "last", []}
                ]}
             ]}} = parse(~S|//x[@a="b"][last()]|)

    assert {:ok, inner} = parse("//x")

    assert {:ok, {:path, {:filter, ^inner, [1.0]}, [{:child, :text, []}]}} =
             parse("(//x)[1]/text()")

    assert {:ok, {:path, ^inner, [@anywhere, {:child, :any, []}]}} = parse("(//x)//*")
  end

  test "operator names and multiplication are context dependent" do
    assert {:ok,
            {:path, :root,
             [
               {:child, {:name, nil, "div"}, []},
               {:child, {:name, nil, "and"}, []},
               {:attribute, {:name, nil, "mod"}, []}
             ]}} = parse("/div/and/@mod")

    assert {:ok, {:binary, "*", {:path, :root, [{:child, :any, []}]}, 2.0}} = parse("/**2")
    assert {:ok, {:binary, "div", 1.0, 2.0}} = parse("1div2")
    assert {:ok, {:path, :context, [{:child, {:name, nil, "a-1"}, []}]}} = parse("a-1")
    assert {:ok, {:binary, "-", {:path, :context, _}, 1.0}} = parse("a -1")
  end

  test "arithmetic, union, comparisons and boolean operators obey XPath 1.0 precedence" do
    assert {:ok, {:binary, "-", {:binary, "-", 4.0, 2.0}, {:binary, "*", 0.5, 3.0}}} =
             parse("4 - 2. - .5 * 3")

    assert {:ok, {:negate, {:binary, "|", _, _}}} = parse("-a|b")

    assert {:ok,
            {:binary, "or",
             {:binary, "and", {:binary, "=", 1.0, {:binary, "<=", 2.0, 3.0}},
              {:call, "true", []}}, {:call, "false", []}}} =
             parse("1 = 2 <= 3 and true() or false()")

    assert {:ok, {:binary, "mod", {:negate, 5.0}, {:negate, 2.0}}} = parse("-5 mod -2")
  end

  test "strings preserve punctuation, quotes, codepoints and whitespace" do
    assert {:ok, {:call, "concat", ["'/@[]", "\"", "a\r\n😀", ""]}} =
             parse("concat(\"'/@[]\", '\"', 'a\r\n😀', '')")

    assert {:error, [%Error{code: :invalid_character, location: %{offset: 3}}]} =
             parse(<<"'é", 0, "'">>)
  end

  test "name resolution, arity and unsupported capabilities fail while compiling" do
    for {source, kind, code} <- [
          {"//q:a", :parse, :unbound_prefix},
          {"false() and @q:*", :parse, :unbound_prefix},
          {"last(1)", :parse, :invalid_arity},
          {"concat('a')", :parse, :invalid_arity},
          {"count()", :parse, :invalid_arity},
          {"id()", :parse, :invalid_arity},
          {"id(1, 2)", :parse, :invalid_arity},
          {"q:extension()", :parse, :unbound_prefix},
          {"up::x", :unsupported, :unsupported_axis},
          {"unknown()", :unsupported, :unsupported_function},
          {"p:extension()", :unsupported, :unsupported_function}
        ] do
      assert {:error, [%Error{format: :xml, kind: ^kind, code: ^code}]} = parse(source)
    end
  end

  test "reports zero-based offsets and one-based XML line and codepoint columns" do
    prefix = "//书[\r\n@名 = '😀' and "

    assert {:error, [%Error{code: :unbound_prefix, location: location}]} =
             parse(prefix <> "q:id]")

    assert location == %{line: 2, column: 14, offset: byte_size(prefix)}

    assert {:error, [%Error{code: :syntax, location: %{line: 3, column: 1, offset: 5}}]} =
             parse("/x[\r\r")
  end

  test "malformed and incomplete expressions never produce a partial AST" do
    for source <- [
          "",
          "\t ",
          "///a",
          "//",
          "/x/",
          "a/ /b",
          "a//",
          "/[1]",
          "[]",
          "a[]",
          "a[",
          "a[@x=]",
          "a]",
          "a[1",
          "a[1]]",
          ".[1]",
          "..[1]",
          "(a",
          "()",
          "a b",
          "/a()",
          "a |",
          "a | -b",
          "a ==",
          "a +",
          "@",
          "@@",
          "child::",
          "a: b",
          "p :book",
          ":a",
          "p:::",
          "p:x:y",
          "p:*()",
          "/p: *",
          "*:a",
          "text('x')",
          "processing-instruction(1)",
          "node(a)",
          "1e3",
          "1..2",
          "'unfinished",
          "count(,)",
          "sum(a,)",
          "1 ! 2",
          "a\u00A0b"
        ] do
      assert {:error, [%Error{kind: :parse, code: :syntax}]} = parse(source), inspect(source)
    end
  end

  test "depth tracks nested constructs, independently of flat path length" do
    assert {:ok, _} = parse("one/two/three/four", 0)
    assert {:ok, _} = parse("//x[1][2][3]", 1)
    assert {:ok, _} = parse("(//x)[last()]", 2)

    for source <- ["((a))", "//x[last()]", "--1", "count(a[b])", "a[b[c]]"] do
      assert {:error,
              [%Error{code: :limit_exceeded, details: %{limit: :max_depth, actual: 2, max: 1}}]} =
               parse(source, 1)
    end

    assert {:error, [%Error{code: :limit_exceeded, location: %{offset: 32}}]} =
             parse(String.duplicate("(", 5000))
  end
end
