defmodule Formata.XML.DTDLexerTest do
  use ExUnit.Case, async: true
  alias Formata.XML.Lexer

  test "DOCTYPE is rejected at the keyword by default" do
    assert {:error, :doctype, _, 9} = Lexer.next("<!DOCTYPE", :idle)
    assert {:more, mode} = Lexer.next("<!DOCTYP", :idle)
    refute Lexer.doctype?(mode)
    assert {:error, :doctype, _, 13} = Lexer.next("E r/>", mode, :forbid)
    assert {:more, mode} = Lexer.next("E", mode, :internal)
    assert Lexer.doctype?(mode)
  end

  test "closing delimiters only count outside literals, comments and processing instructions" do
    for dtd <- [
          "<!DOCTYPE r>",
          "<!DOCTYPE r [] >",
          "<!DOCTYPE r SYSTEM 'a>[b'>",
          ~s(<!DOCTYPE r [<!ENTITY q '"]>'><!ENTITY a "'[>">]>),
          "<!DOCTYPE r [<!-- ]> ' <? > --><?pi ] > \" <!-- ??>] >",
          "<!DOCTYPE r [<!ELEMENT r (#PCDATA)><!ATTLIST r a CDATA '] >'>]>"
        ] do
      assert {:token, :doctype, "<r/>"} = Lexer.next(dtd <> "<r/>", :idle, :internal)

      for at <- 1..(byte_size(dtd) - 1) do
        <<prefix::binary-size(^at), tail::binary>> = dtd
        assert {:more, mode} = Lexer.next(prefix, :idle, :internal)
        assert Lexer.doctype?(mode) == at >= byte_size("<!DOCTYPE")
        assert {:more, ^mode} = Lexer.next("", mode, :internal)
        assert {:token, :doctype, "<r/>"} = Lexer.next(tail <> "<r/>", mode, :internal)
      end
    end
  end

  test "a malformed comment is reported at its double dash across chunks" do
    assert {:more, mode} = Lexer.next("<!DOCTYPE r [<!-- data --", :idle, :internal)
    assert {:error, :syntax, _, 8} = Lexer.next("x-->]>", mode, :internal)
  end

  test "ordinary token boundaries and diagnostics are independent of DTD policy" do
    for data <- [
          "text<e>",
          "<r a='>'>",
          "<?target ] > ?>",
          "<!--DOCTYPE-->",
          "<![CDATA[<!DOCTYPE r>]]>",
          "<!doctype",
          "<r <"
        ] do
      assert Lexer.next(data, :idle) == Lexer.next(data, :idle, :internal)
    end
  end
end
