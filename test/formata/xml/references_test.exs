defmodule Formata.XML.ReferencesTest do
  use ExUnit.Case, async: true

  alias Formata.XML.References

  test "references are expanded once, including delimiters and supplementary characters" do
    for mode <- [:attribute, :text] do
      assert {:ok, "<>&'\"😀😀&quot;&#65;]]>"} =
               References.decode(
                 "&lt;&gt;&amp;&apos;&quot;&#128512;&#x1f600;&amp;quot;&#38;#65;]]&gt;",
                 mode
               )
    end
  end

  test "whitespace normalization applies before expanding references" do
    input = " \t\r\n\n\r&#9;&#xA;&#013;雪"
    assert {:ok, " \t\n\n\n\t\n\r雪"} = References.decode(input, :text)
    assert {:ok, "     \t\n\r雪"} = References.decode(input, :attribute)
  end

  test "reports the input byte offset after earlier references and newline normalization" do
    assert {:error, :syntax, _, 10} = References.decode("雪&amp;\r\n]]>", :text)
    assert {:error, :syntax, _, 10} = References.decode("雪&amp;\r\n<", :attribute)
    assert {:ok, "]]>"} = References.decode("]]>", :attribute)
    assert {:error, :unknown_entity, _, 10} = References.decode("雪&amp;\r\n&missing;", :text)
    assert {:error, :invalid_character, _, 5} = References.decode("&#32;&#xD800;", :text)
  end

  test "rejects malformed references and undeclared entities" do
    for invalid <- [
          "&",
          "&;",
          "&amp",
          "&amp ",
          "&a:b;",
          "&#;",
          "&#x;",
          "&#X41;",
          "&#-1;",
          "&#+65;",
          "&#0x41;",
          "&#x 1;",
          "&#42",
          "&#12a;"
        ] do
      assert {:error, :invalid_reference, _, 0} = References.decode(invalid, :text)
    end

    for name <- ["AMP", "nbsp", "雪"] do
      assert {:error, :unknown_entity, _, 0} = References.decode("&#{name};", :attribute)
    end
  end

  test "numeric references are bounded without a fixed digit-count limit" do
    assert {:ok, "A"} = References.decode("&#x" <> String.duplicate("0", 100_000) <> "41;", :text)

    for invalid <- [
          "&#0;",
          "&#xFFFE;",
          "&#1114112;",
          "&#" <> String.duplicate("9", 100_000) <> ";"
        ] do
      assert {:error, :invalid_character, _, 0} = References.decode(invalid, :text)
    end
  end

  test "many adjacent references are handled without nesting" do
    assert {:ok, value} = References.decode(String.duplicate("&amp;&#x9;", 50_000), :text)
    assert value == String.duplicate("&\t", 50_000)
  end
end
