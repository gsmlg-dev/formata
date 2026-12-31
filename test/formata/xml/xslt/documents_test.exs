defmodule Formata.XML.XSLT.DocumentsTest do
  use ExUnit.Case, async: true
  alias Formata.XML
  alias Formata.XML.{XPath, XSLT}

  @xsl "http://www.w3.org/1999/XSL/Transform"
  defp sheet(body, declarations \\ "") do
    """
    <xsl:stylesheet xmlns:xsl="#{@xsl}" version="1.0" xmlns:d="urn:test" exclude-result-prefixes="d">
      #{declarations}
      <xsl:output method="text"/>
      <xsl:template match="/">#{body}</xsl:template>
    </xsl:stylesheet>
    """
  end

  defp value(expr), do: sheet(~s|<xsl:value-of select="#{expr}"/>|)

  defp lookup(files) do
    fn %{kind: :document, uri: uri} = req ->
      send(self(), req)

      case Map.fetch(files, uri) do
        :error -> {:error, :missing}
        found -> found
      end
    end
  end

  test "compilation is pure, lookups are explicit, and unused branches do no IO" do
    assert {:error, [%{code: :unsupported_function}]} = XPath.compile("document('x')")
    assert {:error, [%{code: :invalid_arity}]} = XSLT.compile(value("document('a', /, /)"))

    assert {:error, [%{code: :invalid_type}]} =
             XSLT.transform("<r/>", value("document('a', 'x')"))

    for ref <- ["file:///none.xml", "https://example.test/path.xml", "relative.xml"] do
      sheet = value("document('#{ref}')")
      compile_only = fn _ -> flunk("compile-time resolver leaked") end
      assert {:ok, program} = XSLT.compile(sheet, resolver: compile_only)

      assert {:error, [%{code: :resolution_failed, details: %{uri: ^ref}}]} =
               XSLT.transform("<r/>", program)

      assert {:error, [%{code: :resolution_failed}]} =
               XSLT.transform("<r/>", sheet, resolver: compile_only)
    end

    assert {:ok, "true"} = XSLT.transform("<r/>", value("true() or document('x')"))
    assert {:ok, "0"} = XSLT.transform("<r/>", value("count(document(/absent))"))
  end

  test "the caller supplies a fresh catalog at runtime, including for compiled programs" do
    style = value("concat(document('../data/q.xml')/v,document('../data/./q.xml')/v)")
    {:ok, program} = XSLT.compile(style, base_uri: "test/styles/main.xsl")
    {:ok, doc} = XML.decode("<v>b</v>")

    for {input, expect} <- [{"<v>a</v>", "aa"}, {doc, "bb"}, {doc.root, "bb"}] do
      assert {:ok, ^expect} =
               XML.transform("<r/>", program,
                 document_resolver: lookup(%{"test/data/q.xml" => input}),
                 max_external_documents: 1,
                 max_external_bytes: 8
               )

      assert_received %{
        kind: :document,
        location: "../data/q.xml",
        uri: "test/data/q.xml",
        base_uri: "test/styles/main.xsl"
      }

      refute_received %{kind: :document}
    end
  end

  test "an empty scalar reference uses the original declaring module, including metadata and prolog" do
    part = """
    <?module child?>
    <xsl:stylesheet xmlns:xsl="#{@xsl}" version="1.0" xmlns:d="urn:test">
      <d:meta>lib</d:meta>
      <xsl:template name="t">
        <xsl:value-of select="document('')/processing-instruction('module')"/>
        <xsl:value-of select="document('')/*/d:meta"/>
        <xsl:value-of select="generate-id(document(''))=generate-id(document('part.xsl'))"/>
      </xsl:template>
    </xsl:stylesheet>
    """

    for directive <- ["include", "import"] do
      style =
        sheet(
          """
          <xsl:call-template name="t"/>
          <xsl:value-of select="document('')/*/d:meta"/>
          <xsl:value-of select="count(document('')/*/xsl:template)"/>
          """,
          ~s|<xsl:#{directive} href="lib/part.xsl"/><d:meta>main</d:meta>|
        )

      {:ok, p} =
        XSLT.compile(style,
          base_uri: "app/main.xsl",
          resolver: fn %{uri: "app/lib/part.xsl"} -> {:ok, part} end
        )

      assert {:ok, "childlibtruemain1"} = XSLT.transform("<r/>", p)
    end

    assert {:ok, "stylesheet"} = XSLT.transform("<r/>", value("local-name(document('')/*)"))
  end

  test "node-set arguments use individual bases, deduplicate and preserve first-load order" do
    source = """
    <r xml:base="sub/">
      <i xml:base="../alt/" href="v.xml"/><i href="v.xml"/><i href="./v.xml"/>
    </r>
    """

    style =
      sheet("""
        <xsl:for-each select="document(r/i/@href)">
          <xsl:value-of select="concat(position(), '/', last(), v)"/>
        </xsl:for-each>
        <xsl:value-of select="count(document(r/i/@href, r/i))"/>
        <xsl:value-of select="document('v.xml',r/i[2]/@href)/v"/>
      """)

    files = %{"a/alt/v.xml" => "<v>A</v>", "a/sub/v.xml" => "<v>B</v>"}

    assert {:ok, "1/2A2/2B1B"} =
             XSLT.transform(source, style,
               source_uri: "a/input.xml",
               base_uri: "b/main.xsl",
               document_resolver: lookup(files)
             )

    assert_received %{uri: "a/alt/v.xml", base_uri: "a/alt/"}
    assert_received %{uri: "a/sub/v.xml", base_uri: "a/sub/"}
    refute_received %{kind: :document}
  end

  test "nested calls resolve against the retrieved document, preserving source identity" do
    style =
      sheet("""
        <xsl:variable name="d" select="document('lib/a.xml')"/>
        <xsl:value-of select="document($d/a/ref)/value"/>
        <xsl:value-of select="generate-id(document('../in.xml', $d))=generate-id(/)"/>
        <xsl:value-of select="generate-id(document('', /))=generate-id(/)"/>
        <xsl:value-of select="generate-id(document('', $d))=generate-id($d)"/>
        <xsl:value-of select="count(document('in.xml') | /)"/>
      """)

    files = %{
      "a/lib/a.xml" => "<a><ref>next.xml</ref></a>",
      "a/lib/next.xml" => "<value>V</value>"
    }

    assert {:ok, "Vtruetruetrue1"} =
             XSLT.transform("<r/>", style,
               base_uri: "a/s.xsl",
               source_uri: "a/in.xml",
               document_resolver: lookup(files)
             )

    assert {:ok, "r"} = XSLT.transform("<r/>", value("name(document('', /)/*)"))
  end

  test "empty second argument recovers for relative references but permits absolute URIs" do
    style = value("concat(count(document('a.xml', /missing)),document('urn:test', /missing))")

    assert {:ok, "0yes"} =
             XSLT.transform("<r/>", style,
               document_resolver: lookup(%{"urn:test" => "<v>yes</v>"})
             )

    assert_received %{uri: "urn:test", base_uri: nil}
    refute_received %{kind: :document}
  end

  test "xml:id selection, short fragments, document order and IDs are document-local" do
    style =
      sheet("""
        <xsl:variable name="first" select="document('a#i')"/>
        <xsl:variable name="all" select="document('b') | / | document('a')"/>
        <xsl:for-each select="$all">
          <xsl:value-of select="concat(/r/@n,id('i'),count(preceding::node() | following::node()))"/>
        </xsl:for-each>
        <xsl:value-of select="generate-id($first)=generate-id(document('./a#%69'))"/>
        <xsl:value-of select="generate-id($first)!=generate-id(document('b#i'))"/>
        <xsl:value-of select="count(document('a#absent'))"/>
        <xsl:value-of select="document('#i', /)"/>
      """)

    xml = fn v -> "<r n='#{v}'><i xml:id='i'>#{v}</i></r>" end

    assert {:ok, "SS0AA0BB0truetrue0S"} =
             XSLT.transform(xml.("S"), style,
               document_resolver: lookup(%{"a" => xml.("A"), "b" => xml.("B")})
             )

    assert_received %{uri: "a", location: "a"}
    assert_received %{uri: "b"}
    refute_received %{kind: :document}
  end

  test "key, id, absolute paths and template patterns follow the current document" do
    style =
      sheet(
        """
        <xsl:variable name="ref" select="r/@k"/>
        <xsl:variable name="d" select="document('data')"/>
        <xsl:apply-templates select="$d/r/i | r/i" mode="join"/>
        <xsl:for-each select="$d">
          <xsl:value-of select="key('d:k', $ref)"/>
          <xsl:value-of select="id($ref)"/>
        </xsl:for-each>
        <xsl:value-of select="key('d:k', $d/r/@k)"/>
        """,
        """
        <xsl:key name="d:k" match="i" use="@xml:id"/>
        <xsl:template mode="join" match="key('d:k','x')">
          <xsl:value-of select="concat(/r/@n,key('d:k','x'),id('x'))"/>
        </xsl:template>
        """
      )

    xml = fn v -> "<r k='x' n='#{v}'><i xml:id='x'>#{v}</i></r>" end
    resolver = lookup(%{"data" => xml.("D")})
    opts = [document_resolver: resolver, max_key_entries: 2, max_key_bytes: 2]
    assert {:ok, "SSSDDDDDS"} = XSLT.transform(xml.("S"), style, opts)

    for key <- [:max_key_entries, :max_key_bytes] do
      assert {:error, [%{code: :limit_exceeded, details: %{limit: ^key, actual: 2}}]} =
               XSLT.transform(xml.("S"), style, Keyword.put(opts, key, 1))
    end
  end

  test "keys may read another document without recursively evaluating its declarations" do
    style =
      sheet(
        ~s|<xsl:value-of select="key('v','lookup')"/>|,
        ~s|<xsl:key name="v" match="i" use="document(@href)/v"/>|
      )

    assert {:ok, "source"} =
             XSLT.transform("<r><i href='other'>source</i></r>", style,
               document_resolver: lookup(%{"other" => "<v>lookup<i href='no'/></v>"})
             )

    assert_received %{uri: "other"}
    refute_received %{kind: :document}
  end

  test "current(), predicate context, sort and globals work on mixed nodes" do
    style =
      sheet(
        """
        <xsl:for-each select="r">
          <xsl:for-each select="document('data')/r/i[@k=current()/@k and /r/@n='D'] | i">
            <xsl:sort select="@v" data-type="number"/>
            <xsl:value-of select="concat($source, /r/@n, .)"/>
          </xsl:for-each>
        </xsl:for-each>
        """,
        ~s|<xsl:variable name="source" select="/r/@n"/>|
      )

    input = "<r n='S' k='x'><i v='2'>B</i></r>"
    data = "<r n='D'><i v='1' k='x'>A</i><i k='y'>ignored</i></r>"

    assert {:ok, "SDASSB"} =
             XSLT.transform(input, style, document_resolver: lookup(%{"data" => data}))
  end

  test "copy-of keeps namespaces and processing instructions and honors whitespace stripping" do
    style = """
    <xsl:stylesheet xmlns:xsl="#{@xsl}" version="1.0">
      <xsl:strip-space elements="*"/>
      <xsl:output omit-xml-declaration="yes"/>
      <xsl:template match="/"><out><xsl:copy-of select="document('data')"/></out></xsl:template>
    </xsl:stylesheet>
    """

    xml = "<?a b?><r xmlns:p='urn:p'>  <p:i>value</p:i> </r>"
    opts = [document_resolver: lookup(%{"data" => xml})]

    assert {:ok, ~s|<out><?a b?><r xmlns:p="urn:p"><p:i>value</p:i></r></out>|} =
             XSLT.transform("<r/>", style, opts)

    assert {:ok, doc} = XSLT.transform_to_document("<r/>", style, opts)
    assert XML.text(doc) == "value"
  end

  test "the URI inside xml:base is relative to the owner's parent" do
    xml = "<r xml:base='d/'><link xml:base='sub/data.xml'/></r>"

    assert {:ok, "ok"} =
             XSLT.transform(xml, value("document(r/link/@xml:base)"),
               source_uri: "app/start.xml",
               document_resolver: lookup(%{"app/d/sub/data.xml" => "<v>ok</v>"})
             )

    assert_received %{uri: "app/d/sub/data.xml", base_uri: "app/d/"}
  end

  test "per-run caches cannot cross concurrent calls or mutate a compiled program" do
    {:ok, p} = XSLT.compile(value("concat(document('a'),document('a'))"))

    results =
      1..16
      |> Task.async_stream(fn i ->
        XSLT.transform("<in/>", p, document_resolver: fn _ -> {:ok, "<v>#{i}</v>"} end)
      end)
      |> Enum.to_list()

    assert results == for(i <- 1..16, do: {:ok, {:ok, "#{i}#{i}"}})
    assert {:error, [%{code: :resolution_failed}]} = XSLT.transform("<in/>", p)
  end

  test "runtime options are validated and do not change compilation" do
    style = value("document('x')")

    for opts <- [
          [source_uri: 3],
          [source_uri: <<255>>],
          [document_resolver: true],
          [max_external_documents: 0],
          [max_external_bytes: -1],
          [source_uri: "a", source_uri: "b"]
        ] do
      assert {:error, [%{code: :invalid_option}]} = XSLT.transform("<r/>", style, opts)
    end

    assert {:error, [%{code: :invalid_location}]} =
             XSLT.transform("<r/>", style, source_uri: "a#b")

    assert {:error, [%{code: :invalid_option}]} =
             XSLT.compile(style, document_resolver: lookup(%{}))

    {:ok, p} = XSLT.compile(style)
    assert {:error, [%{code: :invalid_option}]} = XSLT.transform("<r/>", p, resolver: lookup(%{}))
  end

  test "invalid URIs and unsupported fragments fail before calling the resolver" do
    for ref <- ["a%xy", "a#xpointer(/)", "a#%FF", "a#%2", "a#x#y", String.duplicate("x", 8193)] do
      assert {:error, [%{code: :invalid_location}]} =
               XSLT.transform("<r/>", value("document('#{ref}')"), document_resolver: lookup(%{}))
    end

    refute_received %{kind: :document}
  end

  test "resolver failures are structured and exceptions do not leak callback data" do
    {:ok, p} = XSLT.compile(value("document('x')"))

    for {resolver, reason} <- [
          {fn _ -> raise "private" end, RuntimeError},
          {fn _ -> throw("private") end, :throw},
          {fn _ -> exit("private") end, :exit},
          {fn _ -> {:error, :not_in_catalog} end, :not_in_catalog}
        ] do
      assert {:error,
              [%{code: :resolution_failed, details: %{kind: :document, reason: ^reason}} = e]} =
               XSLT.transform("<r/>", p, document_resolver: resolver)

      refute inspect(e) =~ "private"
    end

    for reply <- [:error, {:ok, nil}, {:ok, %{}}, "<r/>"] do
      assert {:error, [%{code: :invalid_resolver}]} =
               XSLT.transform("<r/>", p, document_resolver: fn _ -> reply end)
    end
  end

  test "secondary documents use the XML parser and the per-input XML limits" do
    {:ok, program} = XSLT.compile(value("document('x')"))

    for {input, opts, expected} <- [
          {"<!DOCTYPE v><v/>", [], :doctype},
          {"<v><a/></v>", [max_depth: 0], :limit_exceeded},
          {"<v><a/></v>", [max_nodes: 1], :limit_exceeded},
          {"<v><a/></v>", [max_bytes: 5], :limit_exceeded},
          {"<v x='1'/>", [max_attributes: 0], :limit_exceeded},
          {"<v>long text</v>", [max_string_bytes: 5], :limit_exceeded}
        ] do
      assert {:error, [%{code: ^expected}]} =
               XSLT.transform(
                 "<r/>",
                 program,
                 [document_resolver: lookup(%{"x" => input})] ++ opts
               )
    end

    assert {:error, [%{kind: :parse}]} =
             XSLT.transform("<r/>", program, document_resolver: lookup(%{"x" => "<v>"}))
  end

  test "document count, bytes and index size have aggregate limits across lookups" do
    style = value("count(document('a') | document('b') | document('./a'))")
    {:ok, doc} = XML.decode("<b/>")

    for b <- ["<b/>", doc, doc.root] do
      files = %{"a" => "<a/>", "b" => b}

      opts = [
        document_resolver: lookup(files),
        max_external_documents: 2,
        max_external_bytes: 8,
        max_index_nodes: 6
      ]

      assert {:ok, "2"} = XSLT.transform("<r/>", style, opts)
      assert_received %{uri: "a"}
      assert_received %{uri: "b"}
      refute_received %{kind: :document}

      for {key, limit} <- [max_external_documents: 1, max_external_bytes: 7, max_index_nodes: 5] do
        assert {:error, [%{code: :limit_exceeded, details: %{limit: ^key, max: ^limit}}]} =
                 XSLT.transform("<r/>", style, Keyword.put(opts, key, limit))

        assert_received %{uri: "a"}
        if key == :max_external_bytes, do: assert_received(%{uri: "b"})
        refute_received %{kind: :document}
      end
    end
  end

  test "nested document calls consume the same operation and index limits" do
    style = value("document(document('a')/r/ref)")
    files = %{"a" => "<r><ref>b</ref></r>", "b" => "<v>yes</v>"}
    opts = [document_resolver: lookup(files)]
    assert {:ok, "yes"} = XSLT.transform("<r/>", style, opts)

    for {key, n} <- [max_external_documents: 1, max_index_nodes: 7, max_operations: 12] do
      assert {:error, [%{code: :limit_exceeded, details: %{limit: ^key}}]} =
               XSLT.transform("<r/>", style, Keyword.put(opts, key, n))
    end
  end

  test "unused key declarations cause no runtime fetch" do
    style = sheet("ok", ~s|<xsl:key name="v" match="i" use="document('other')/v"/>|)
    assert {:ok, "ok"} = XSLT.transform("<i/>", style)
  end

  test "a single URI cannot alias different source and stylesheet trees" do
    style = value("generate-id(document(''))=generate-id(/)")
    {:ok, p} = XSLT.compile(style, base_uri: "app/sheet.xsl")

    assert {:error, [%{code: :invalid_option}]} =
             XSLT.transform("<r/>", p, source_uri: "app/./sheet.xsl")

    assert {:ok, "true"} = XSLT.transform(style, p, source_uri: "app/sheet.xsl")
  end
end
