defmodule Formata.XML.XSLT.ReferenceTest do
  use ExUnit.Case, async: true

  alias Formata.XML
  alias Formata.XML.XSLT

  @python System.get_env("FORMATA_XPATH_REFERENCE_PYTHON") || System.find_executable("python3")
  unless @python &&
           match?(
             {_, 0},
             System.cmd(@python, ["-I", "-c", "from lxml import etree"], stderr_to_stdout: true)
           ) do
    @tag skip: "install test-only lxml for independent XSLT checks"
  end

  @tag :python
  test "compare modular stylesheets, keys, attribute sets, numbering and output methods with libxslt" do
    styles = numbering() ++ keys() ++ modular() ++ serializers()
    inputs = for n <- [0, 1, 2, 4, 7, 12, 28], do: source(n)

    script = ~S"""
    import json, sys
    from lxml import etree
    styles, sources, modules = json.loads(sys.argv[1])

    class Catalog(etree.Resolver):
        def resolve(self, uri, public_id, context):
            return self.resolve_string(modules[uri], context)

    parser = etree.XMLParser(resolve_entities=False, no_network=True)
    parser.resolvers.add(Catalog())
    docs = [etree.fromstring(source.encode()) for source in sources]
    for method, style in styles:
        root = etree.fromstring(style.encode(), parser, base_url='catalog/main.xsl')
        transform = etree.XSLT(root, access_control=etree.XSLTAccessControl.DENY_ALL)
        row = [str(transform(doc)) for doc in docs]
        if method != 'text':
            row = [value.removesuffix('\n') for value in row]
        print(json.dumps(row))
    """

    args = JSON.encode!([styles, inputs, modules()])
    {out, status} = System.cmd(@python, ["-I", "-c", script, args], stderr_to_stdout: true)
    assert status == 0, out
    rows = String.split(out, "\n", trim: true)
    assert length(rows) == length(styles)
    files = modules()
    opts = [base_uri: "catalog/main.xsl", resolver: fn %{uri: uri} -> Map.fetch(files, uri) end]

    for {[method, style], row} <- Enum.zip(styles, rows) do
      expected = JSON.decode!(row)
      assert length(expected) == length(inputs)
      assert {:ok, program} = XSLT.compile(style, opts)

      for {source, ref} <- Enum.zip(inputs, expected) do
        assert {:ok, actual} = XSLT.transform(source, program)

        assert normalize(method, actual) == normalize(method, ref),
               "style #{style}\nsource #{source}\nactual #{actual}\nexpected #{ref}"
      end
    end
  end

  # Canonical XML ignores attribute order. Text and HTML comparisons use
  # exact bytes apart from libxslt's serializer-added trailing newline.
  defp normalize("xml", value) do
    assert {:ok, canonical} = XML.canonicalize(value)
    canonical
  end

  defp normalize(_, value), do: value

  defp source(n) do
    groups =
      for i <- [1, 2], into: "" do
        children =
          for j <- 1..n//1, into: "" do
            tag = if rem(j, 3) == 0, do: "other", else: "i"
            k = rem(i + j, 5)
            ~s(<#{tag} k="#{k}" n="#{j}">#{i}.#{j}<v>#{k}</v><v>#{i}</v></#{tag}>)
          end

        "<group>#{children}</group>"
      end

    ~s(<r title="雪 &amp; tea"><q>2</q><q>1</q>#{groups}</r>)
  end

  defp sheet(body) do
    """
    <xsl:stylesheet version="1.0" xmlns:xsl="http://www.w3.org/1999/XSL/Transform">
      #{body}
    </xsl:stylesheet>
    """
  end

  defp program(body, method \\ "xml", top \\ "") do
    source =
      sheet("""
      #{top}
      <xsl:output method="#{method}" omit-xml-declaration="yes" encoding="UTF-8" indent="no"/>
      <xsl:template match="/">#{body}</xsl:template>
      """)

    [method, source]
  end

  defp numbering do
    options = [
      "",
      ~s(count="i|other"),
      ~s(level="single" count="group"),
      ~s(level="any" count="i | other"),
      ~s(level="any" from="group"),
      ~s(level="multiple" count="group|i|other"),
      ~s|value="position()"|
    ]

    for rule <- options, format <- ["1", "[01]", "A", "a", "I", "i", "(A-01)"] do
      program("""
      <out><xsl:for-each select="r/group/*">
        <xsl:number #{rule} format="#{format}"/><xsl:text>|</xsl:text>
      </xsl:for-each></out>
      """)
    end
  end

  defp keys do
    for use <- ["@k", "v", "string(v[1])"], lookup <- ["'2'", "r/q", "r/q[1]"] do
      top = """
      <xsl:key name="k" match="i" use="#{use}"/>
      <xsl:key name="k" match="other" use="#{use}"/>
      """

      program(
        """
        <out><xsl:for-each select="key('k',#{lookup})"><v k="{@k}" n="{@n}"/></xsl:for-each></out>
        """,
        "xml",
        top
      )
    end
  end

  defp modules do
    %{
      "catalog/base.xsl" =>
        sheet("""
        <xsl:attribute-set name="s">
          <xsl:attribute name="n"><xsl:value-of select="@n"/></xsl:attribute>
        </xsl:attribute-set>
        <xsl:template match="i|other" priority="42"><base name="{name()}"/></xsl:template>
        """),
      "catalog/extra.xsl" =>
        sheet("""
        <xsl:attribute-set name="t" use-attribute-sets="s">
          <xsl:attribute name="key"><xsl:value-of select="@k"/></xsl:attribute>
        </xsl:attribute-set>
        <xsl:template name="extra"><extra xsl:use-attribute-sets="t"/></xsl:template>
        """)
    }
  end

  defp modular do
    src =
      sheet("""
      <xsl:import href="base.xsl"/>
      <xsl:include href="extra.xsl"/>
      <xsl:attribute-set name="s">
        <xsl:attribute name="pos"><xsl:value-of select="position()"/></xsl:attribute>
      </xsl:attribute-set>
      <xsl:template match="/"><out><xsl:apply-templates select="r/group/*"/></out></xsl:template>
      <xsl:template match="i">
        <xsl:element name="item" use-attribute-sets="s">
          <xsl:apply-imports/>
          <xsl:call-template name="extra"/>
        </xsl:element>
      </xsl:template>
      """)

    [["xml", src]]
  end

  defp serializers do
    for method <- ["html", "text"],
        body <- [
          ~s(<html><head><title>Tea</title></head><body><hr/><div><xsl:value-of select="r/@title"/></div></body></html>),
          ~s(<p><xsl:for-each select="r/group/i"><input checked="checked" value="{@k}"/></xsl:for-each></p>),
          ~s(<a href="/雪?a=1&amp;b=2">a &amp; b</a><br/>),
          ~s|<style>p &gt; a</style><script>if (a &lt; b) x</script>|,
          ~s(<xsl:comment>start</xsl:comment><xsl:processing-instruction name="p">x</xsl:processing-instruction><div/>),
          ~s(<ul><xsl:for-each select="r/group/*"><li><xsl:value-of select="."/></li></xsl:for-each></ul>)
        ] do
      program(body, method)
    end
  end
end
