defmodule Formata.XML.ResourceTest do
  use ExUnit.Case, async: true

  alias Formata.XML.{Resource, XSLT}

  test "relative catalog paths have no implicit root or working directory" do
    assert Resource.resolve(nil, "../a/./b/../c") == "../a/c"
    assert Resource.resolve("a/main.xsl", "../../part.xsl") == "../part.xsl"
    assert Resource.resolve("a/main.xsl?x", "?y") == "a/main.xsl?y"
    assert Resource.resolve("a/main.xsl?x", "") == "a/main.xsl?x"
    assert Resource.resolve("a/main.xsl", "资料 x.xml") == "a/%E8%B5%84%E6%96%99%20x.xml"
    assert Resource.resolve("/a/main.xsl", "../../part.xsl") == "/part.xsl"
    assert Resource.resolve("a/main.xsl", "../urn:part") == "./urn:part"
    assert Resource.resolve(nil, "a/..///remote") == ".///remote"
  end

  test "absolute and authority-relative references keep the intended URI components" do
    base = "https://example.test/a/b/main.xsl?old"

    assert Resource.resolve(base, ".././c.xml?new") == "https://example.test/a/c.xml?new"
    assert Resource.resolve(base, "//other.test/p") == "https://other.test/p"
    assert Resource.resolve(base, "file:///a/../b") == "file:///b"
    assert Resource.resolve("//example.test/a/", "../p") == "//example.test/p"
  end

  test "reject fragments, malformed references and oversized results before resolution" do
    for ref <- [
          "p#part",
          "p#",
          "p%",
          "p%F",
          "p%xx",
          <<255>>,
          String.duplicate("a", 8193),
          String.duplicate(" ", 2800)
        ] do
      assert {:xml_resource, %Formata.Error{code: :invalid_location}} =
               catch_throw(Resource.resolve("a/main.xsl", ref))
    end

    assert {:xml_resource, %Formata.Error{code: :invalid_location}} =
             catch_throw(Resource.resolve(String.duplicate("s", 8191) <> "/", "x"))
  end

  test "a resolver exit becomes a diagnostic without exposing its reason" do
    assert {:error, :exit} = Resource.request(fn _ -> exit("private") end, %{})
    assert {:error, :throw} = Resource.request(fn _ -> throw("private") end, %{})
    assert {:error, RuntimeError} = Resource.request(fn _ -> raise "private" end, %{})
  end

  test "dynamic xml:base on a literal result element stays a result attribute" do
    sheet = """
    <xsl:stylesheet xmlns:xsl="http://www.w3.org/1999/XSL/Transform" version="1.0">
      <xsl:output omit-xml-declaration="yes"/>
      <xsl:template match="/">
        <out xml:base="{/r/@url}"/>
      </xsl:template>
    </xsl:stylesheet>
    """

    assert {:ok, ~s|<out xml:base="sub/"/>|} = XSLT.transform("<r url='sub/'/>", sheet)
  end

  test "the effective XML base is scoped to each import and include" do
    main = """
    <xsl:stylesheet xmlns:xsl="http://www.w3.org/1999/XSL/Transform" version="1.0" xml:base="lib/">
      <xsl:import xml:base="../imports/" href="one.xsl"/>
      <xsl:include xml:base="" href="two.xsl"/>
    </xsl:stylesheet>
    """

    child = """
    <xsl:stylesheet xmlns:xsl="http://www.w3.org/1999/XSL/Transform" version="1.0">
      <xsl:include href="sub/three.xsl"/>
    </xsl:stylesheet>
    """

    empty = ~s|<xsl:stylesheet xmlns:xsl="http://www.w3.org/1999/XSL/Transform" version="1.0"/>|

    resolver = fn req ->
      send(self(), req)
      {:ok, if(req.kind == :import, do: child, else: empty)}
    end

    assert {:ok, _} = XSLT.compile(main, base_uri: "s/./main.xsl", resolver: resolver)

    assert_received %{kind: :import, base_uri: "s/imports/", uri: "s/imports/one.xsl"}

    assert_received %{
      kind: :include,
      base_uri: "s/imports/one.xsl",
      uri: "s/imports/sub/three.xsl"
    }

    assert_received %{kind: :include, base_uri: "s/lib/", uri: "s/lib/two.xsl"}
  end
end
