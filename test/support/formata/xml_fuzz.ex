defmodule Formata.XMLFuzz do
  @moduledoc false
  alias Formata.{Error, Schema, XML}
  alias Formata.Schema.XMLInference
  alias Formata.XML.{XPath, XSLT}

  @values [
    "",
    "0",
    "17",
    "-3",
    "true",
    "0.5",
    "2020-02-29",
    "雪",
    "&amp;",
    "a&#xD;b",
    "&#9;",
    "&lt;tag&gt;",
    "<![CDATA[a<b]]>",
    "a<!--x-->b",
    "a<?p i?>b"
  ]
  @ops ["+", "-", "*", " div ", " mod ", "=", "!="]
  @parts [
    "0",
    "-1",
    ".5",
    "1",
    "17",
    "number('')",
    "position()",
    "count(//i)",
    "sum(//i/@id)",
    "/r/i",
    "true()"
  ]
  @sheet """
  <xsl:stylesheet version="1.0" xmlns:xsl="http://www.w3.org/1999/XSL/Transform">
    <xsl:key name="k" match="i" use="@id"/>
    <xsl:template match="/"><out><xsl:for-each select="r/i">
      <item id="{@id}"><xsl:number/><xsl:value-of select="key('k', @id)"/></item>
    </xsl:for-each></out></xsl:template>
  </xsl:stylesheet>
  """
  @xsd """
  <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">
    <xs:element name="r"><xs:complexType><xs:sequence>
      <xs:element name="i" maxOccurs="unbounded"><xs:complexType mixed="true">
        <xs:attribute name="id" type="xs:positiveInteger" use="required"/>
      </xs:complexType></xs:element>
    </xs:sequence></xs:complexType></xs:element>
  </xs:schema>
  """

  def run(seed, cases) when is_integer(seed) and cases > 0 do
    {:ok, stylesheet} = XSLT.compile(@sheet)

    {:ok, external} =
      XSLT.compile(String.replace(@sheet, ~s|select="r/i"|, ~s|select="document('copy')/r/i"|))

    {:ok, schema} = Schema.xml_schema(@xsd)

    for i <- 1..cases do
      :rand.seed(:exsss, {seed, i, 19})

      try do
        exercise(stylesheet, external, schema)
      rescue
        e ->
          reraise RuntimeError,
                  [message: "XML seed=#{seed} case=#{i}: #{Exception.message(e)}"],
                  __STACKTRACE__
      end
    end

    :ok
  end

  defp exercise(stylesheet, external, schema) do
    n = :rand.uniform(8)
    children = for id <- 1..n, into: "", do: ~s(<i id="#{id}">#{Enum.random(@values)}</i>)
    source = "<r>" <> children <> "</r>"
    {:ok, doc} = XML.decode(source)
    round_trip(doc)
    {:ok, canonical} = XML.canonicalize(doc)
    {:ok, ^canonical} = XML.canonicalize(canonical)
    :ok = Formata.validate(doc, schema)
    {:ok, inferred} = XMLInference.generate(doc)
    {:ok, check} = Schema.xml_schema(inferred)
    :ok = Formata.validate(source, check)

    {:ok, output} = XML.transform(doc, stylesheet)
    # Drive the same template, key lookup and numbering over a different
    # tree. Conflicting keys in the principal input must stay invisible.
    {:ok, ^output} =
      XML.transform("<r><i id='1'>other</i></r>", external,
        document_resolver: fn %{uri: "copy"} -> {:ok, source} end
      )

    {:ok, result} = XML.decode(output)
    {:ok, count} = XML.xpath(result, "count(/out/item)")
    true = count == n

    expr =
      "(" <> Enum.random(@parts) <> " " <> Enum.random(@ops) <> " " <> Enum.random(@parts) <> ")"

    {:ok, plan} = XPath.compile(expr)
    {:ok, value} = XML.xpath(doc, plan)
    {:ok, ^value} = XML.xpath(doc, expr)
    {:ok, ctx} = XPath.prepare(doc)
    {:ok, ^value} = XML.xpath(ctx, plan)
    {:ok, ^value} = XML.xpath(ctx, expr)
    {:ok, previous} = XML.xpath(ctx, "count(//i/preceding-sibling::i[1])")
    true = previous == n - 1
    {:ok, same} = XML.xpath(ctx, "count(//i | //i[1] | //i[last()])")
    true = same == n

    # Byte mutations deliberately include invalid UTF-8 and truncated markup.
    # A valid mutation must still satisfy the API contract.
    case XML.decode(mutate(source)) do
      {:ok, mutated} ->
        round_trip(mutated)
        check_validation(Formata.validate(mutated, schema))
        check(XMLInference.infer(mutated))

      error ->
        check_error(error)
    end

    case XPath.compile(mutate(expr)) do
      {:ok, compiled} -> check(XML.xpath(doc, compiled, max_operations: 10000))
      error -> check_error(error)
    end

    case XSLT.compile(mutate(@sheet)) do
      {:ok, sheet} ->
        check(XML.transform(doc, sheet, max_operations: 10000, max_output_bytes: 4096))

      error ->
        check_error(error)
    end

    case Schema.xml_schema(mutate(@xsd)) do
      {:ok, xsd} -> check_validation(Formata.validate(doc, xsd, max_operations: 10000))
      error -> check_error(error)
    end
  end

  defp round_trip(doc) do
    {:ok, binary} = XML.encode(doc)
    {:ok, parsed} = XML.decode(binary)
    {:ok, ^binary} = XML.encode(parsed)
  end

  defp check_validation(:ok), do: :ok
  defp check_validation(error), do: check_error(error)
  defp check({:ok, _}), do: :ok
  defp check(error), do: check_error(error)

  defp check_error({:error, [%Error{} | _] = errors}) do
    true =
      Enum.all?(errors, &match?(%Error{code: code} when is_atom(code) and not is_nil(code), &1))
  end

  defp mutate(input) do
    offset = :rand.uniform(byte_size(input)) - 1
    <<before::binary-size(^offset), byte, after_byte::binary>> = input
    extra = Enum.random(["/", "<", ":", "}", "#", "0", "&#0;", "雪", <<:rand.uniform(256) - 1>>])

    case :rand.uniform(5) do
      1 -> before
      2 -> before <> after_byte
      3 -> before <> extra <> after_byte
      4 -> before <> extra <> <<byte>> <> after_byte
      5 -> before <> <<byte, byte>> <> after_byte
    end
  end
end
