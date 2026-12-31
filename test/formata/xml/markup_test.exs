defmodule Formata.XML.MarkupTest do
  use ExUnit.Case, async: true

  alias Formata.XML.{Declaration, Markup, ProcessingInstruction}

  test "declaration fields have a fixed order and canonical values" do
    assert {:declaration, %Declaration{version: "1.0", encoding: nil, standalone: nil}} =
             Markup.parse("<?xml version='1.0'?>", 0)

    assert {:declaration, %Declaration{encoding: "UTF-8", standalone: true}} =
             Markup.parse("<?xml\tversion = \"1.0\"\r\nencoding='uTf-8' standalone='yes' ?>", 0)

    assert {:declaration, %Declaration{encoding: nil, standalone: false}} =
             Markup.parse("<?xml version='1.0' standalone='no'?>", 0)

    assert {:error, :unsupported_version, _, _} = Markup.parse("<?xml version='1.1'?>", 0)

    assert {:declaration, %Declaration{encoding: "ISO-8859-1"}} =
             Markup.parse("<?xml version='1.0' encoding='iso-8859-1'?>", 0)

    assert {:error, :unsupported_encoding, _, _} =
             Markup.parse("<?xml version='1.0' encoding='ISO-8859-2'?>", 0)

    for input <- [
          "<?xml?>",
          "<?xml version='1.'?>",
          "<?xml version='1.&#48;'?>",
          "<?xml version='1.0' encoding='8-bit'?>",
          "<?xml version='1.0' encoding='a b'?>",
          "<?xml encoding='UTF-8'?>",
          "<?xml version='1.0' version='1.0'?>",
          "<?xml version='1.0'standalone='no'?>",
          "<?xml version='1.0' standalone='YES'?>",
          "<?xml version='1.0' standalone='yes' encoding='UTF-8'?>"
        ] do
      assert {:error, :syntax, _, _} = Markup.parse(input, 0)
    end
  end

  test "PIs normalize literal line endings and strip only the separator" do
    assert {:pi, %ProcessingInstruction{target: "xml-stylesheet", data: "href='a&b'\nextra\n "}} =
             Markup.parse("<?xml-stylesheet  \t\r\nhref='a&b'\r\nextra\r ?>", 0)

    assert {:pi, %ProcessingInstruction{target: "空", data: ""}} = Markup.parse("<?空?>", 0)

    for input <- ["<?xMl?>", "<?a:b?>", "<? a?>", "<?x=1?>"] do
      assert {:error, :syntax, _, _} = Markup.parse(input, 0)
    end
  end

  test "lexical names and attribute order are retained until namespace resolution" do
    assert {:start, "p:目录", [{"p:a", "x y\t&>"}, {"xmlns:p", "urn:test"}], true} =
             Markup.parse("<p:目录 p:a \t= 'x\r\ny&#9;&amp;>' xmlns:p=\"urn:test\" />", 2)

    assert {:start, "root", [], false} = Markup.parse("<root  >", 0)
    assert {:end, "p:目录"} = Markup.parse("</p:目录 \r\n>", 0)

    for input <- ["< root>", "<x a=1>", "<x a='1'b='2'>", "<x / >", "</x a='1'>", "</ x>"] do
      assert {:error, :syntax, _, _} = Markup.parse(input, 3)
    end
  end

  test "limits and syntax errors report raw UTF-8 byte offsets" do
    prefix = "<名 xmlns='urn:example' "
    offset = byte_size(prefix)
    assert {:error, :limit_exceeded, _, ^offset} = Markup.parse(prefix <> "a='1'/>", 1)

    attr = prefix <> "a=\"雪\r\n"
    offset = byte_size(attr)
    assert {:error, :unknown_entity, _, ^offset} = Markup.parse(attr <> "&bogus;\"/>", 2)
    assert {:error, :syntax, _, ^offset} = Markup.parse(attr <> "<\"/>", 2)
  end
end
