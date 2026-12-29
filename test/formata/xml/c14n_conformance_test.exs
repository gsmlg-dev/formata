defmodule Formata.XML.C14N.ConformanceTest do
  use ExUnit.Case, async: true

  alias Formata.XML

  # Full-document reference bytes from libxml2 2.14.6 via lxml 6.1.1
  # (method="c14n"). For #default use xmlC14NDocDumpMemory directly since
  # lxml filters that token. No reference implementation is needed at runtime.
  test "mixed content and document boundaries with and without comments" do
    source =
      ~s(<?xml version="1.0" encoding="UTF-8"?>\r\n<!--前--><?one   A & ˚?>\r\n<!--x-->) <>
        ~s(<r a="x&#xD;&#x9;&#xA; &gt;&quot;&amp;&lt;">a\r\nb<!--mid-->) <>
        "<![CDATA[<>&\rZ]]>&#xD;<?inner?>c</r><!--end-->\r\n<?two?>"

    without =
      "<?one A & ˚?>\n" <>
        ~s(<r a="x&#xD;&#x9;&#xA; >&quot;&amp;&lt;">a\nb&lt;&gt;&amp;\nZ&#xD;<?inner?>c</r>) <>
        "\n<?two?>"

    with_comments =
      "<!--前-->\n<?one A & ˚?>\n<!--x-->\n" <>
        ~s(<r a="x&#xD;&#x9;&#xA; >&quot;&amp;&lt;">a\nb<!--mid-->&lt;&gt;&amp;\nZ&#xD;<?inner?>c</r>) <>
        "\n<!--end-->\n<?two?>"

    for mode <- [:inclusive, :exclusive] do
      check(source, without, mode: mode, with_comments: false)
      check(source, with_comments, mode: mode, with_comments: true)
    end
  end

  test "declarations sort by prefix but attributes sort by expanded name" do
    source =
      ~s(<r xmlns:z="urn:a" xmlns="urn:d" xmlns:a="urn:z" xmlns:q="urn:a" ) <>
        ~s(xmlns:xml="http://www.w3.org/XML/1998/namespace" ) <>
        ~s(a:b="1" z:c="2" q:a="3" z="4" xml:lang="en" A="5" 雪="6"/>)

    expected =
      ~s(<r xmlns="urn:d" xmlns:a="urn:z" xmlns:q="urn:a" xmlns:z="urn:a" ) <>
        ~s(A="5" z="4" 雪="6" xml:lang="en" q:a="3" z:c="2" a:b="1"></r>)

    for mode <- [:inclusive, :exclusive], do: check(source, expected, mode: mode)
  end

  test "inclusive prefixes retain QName bindings and the default across resets" do
    source =
      ~s(<a:r xmlns:a="urn:a" xmlns:b="urn:b" xmlns="urn:d" xmlns:q="urn:q">) <>
        ~s(<a:i b:n="x"><k xmlns="urn:d"/><b:y xmlns:b="urn:c"><y xmlns=""/></b:y></a:i>) <>
        ~s(<b:z/><a:z xmlns="" q="q:Type"/></a:r>)

    inclusive =
      ~s(<a:r xmlns="urn:d" xmlns:a="urn:a" xmlns:b="urn:b" xmlns:q="urn:q">) <>
        ~s(<a:i b:n="x"><k></k><b:y xmlns:b="urn:c"><y xmlns=""></y></b:y></a:i>) <>
        ~s(<b:z></b:z><a:z xmlns="" q="q:Type"></a:z></a:r>)

    exclusive =
      ~s(<a:r xmlns:a="urn:a"><a:i xmlns:b="urn:b" b:n="x"><k xmlns="urn:d"></k>) <>
        ~s(<b:y xmlns:b="urn:c"><y></y></b:y></a:i><b:z xmlns:b="urn:b"></b:z>) <>
        ~s(<a:z q="q:Type"></a:z></a:r>)

    explicit =
      ~s(<a:r xmlns="urn:d" xmlns:a="urn:a" xmlns:q="urn:q"><a:i xmlns:b="urn:b" b:n="x">) <>
        ~s(<k></k><b:y xmlns:b="urn:c"><y xmlns=""></y></b:y></a:i>) <>
        ~s(<b:z xmlns:b="urn:b"></b:z><a:z xmlns="" q="q:Type"></a:z></a:r>)

    check(source, inclusive, mode: :inclusive)
    check(source, exclusive, mode: :exclusive)
    check(source, explicit, mode: :exclusive, inclusive_prefixes: ["#default", "q"])
  end

  test "exclusive output compares against rendered ancestors and isolates siblings" do
    source =
      ~s(<r xmlns="urn:d" xmlns:a="urn:v1" xmlns:x="urn:x"><x:s xmlns:a="urn:v2" xmlns="">) <>
        ~s(<a:i/><j/><x:z xmlns="urn:d"><k/></x:z></x:s><a:i/><q xmlns=""/><p xmlns="urn:d"/></r>)

    expected =
      ~s(<r xmlns="urn:d"><x:s xmlns:x="urn:x"><a:i xmlns:a="urn:v2"></a:i>) <>
        ~s(<j xmlns=""></j><x:z><k></k></x:z></x:s><a:i xmlns:a="urn:v1"></a:i>) <>
        ~s(<q xmlns=""></q><p></p></r>)

    check(source, expected, mode: :exclusive)
  end

  defp check(source, expected, opts) do
    assert {:ok, doc} = XML.decode(source)
    assert XML.canonicalize(doc, opts) == {:ok, expected}
    assert {:ok, reparsed} = XML.decode(expected)
    assert XML.canonicalize(reparsed, opts) == {:ok, expected}
  end
end
