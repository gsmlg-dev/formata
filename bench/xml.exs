# MIX_ENV=test mix run --no-start bench/xml.exs [--records 10,100,1000 --iterations 21]
#
# Each row runs in a fresh process, with warmup before sampling. Setup, task
# startup and result checks are outside the measurement. Times include GC.
# Raw and compiled rows use the same decoded document. Only the raw rows
# compile the expression, stylesheet or XSD on each invocation. Streaming
# includes parsing the input chunks and consuming the complete result.
defmodule XMLBench do
  alias Formata.{Schema, XML}
  alias Formata.Schema.XMLInference
  alias Formata.XML.{XPath, XSLT}
  alias Formata.XML.Stream, as: XMLStream

  @warmup 3
  @query "/r/i[@active='yes']/text()"
  @sheet """
  <xsl:stylesheet version="1.0" xmlns:xsl="http://www.w3.org/1999/XSL/Transform">
    <xsl:output omit-xml-declaration="yes"/>
    <xsl:template match="/">
      <out><xsl:value-of select="count(r/i[@active='yes'])"/></out>
    </xsl:template>
  </xsl:stylesheet>
  """
  @xsd """
  <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">
    <xs:element name="r">
      <xs:complexType>
        <xs:sequence>
          <xs:element name="i" maxOccurs="unbounded">
            <xs:complexType>
              <xs:simpleContent>
                <xs:extension base="xs:positiveInteger">
                  <xs:attribute name="active" type="xs:string" use="required"/>
                </xs:extension>
              </xs:simpleContent>
            </xs:complexType>
          </xs:element>
        </xs:sequence>
      </xs:complexType>
    </xs:element>
  </xs:schema>
  """

  def run(args) do
    {opts, rest} = OptionParser.parse!(args, strict: [records: :string, iterations: :integer])

    sizes =
      Keyword.get(opts, :records, "10,100,1000")
      |> String.split(",")
      |> Enum.map(&String.to_integer/1)

    iterations = Keyword.get(opts, :iterations, 21)

    # A root and two XML nodes per record must fit the default parser budget.
    unless rest == [] and iterations > 0 and Enum.all?(sizes, &(&1 in 1..49_999)) do
      raise ArgumentError, "expected --records 1..49999 (comma-separated) and --iterations >= 1"
    end

    IO.puts(
      "# Elixir #{System.version()} OTP #{System.otp_release()} schedulers=#{System.schedulers_online()} warmup=#{@warmup} iterations=#{iterations}"
    )

    IO.puts("records\tbytes\tworkload\tmedian_us\tp95_us\tmedian_reductions\tp95_reductions")
    Enum.each(sizes, &benchmark(&1, iterations))
  end

  defp benchmark(n, iterations) do
    rows =
      for i <- 1..n do
        active = if rem(i, 2) == 1, do: "yes", else: "no"
        ~s(<i active="#{active}">#{i}</i>)
      end

    xml = IO.iodata_to_binary(["<r>", rows, "</r>"])
    bytes = byte_size(xml)

    chunks =
      for offset <- 0..(bytes - 1)//4096, do: binary_part(xml, offset, min(4096, bytes - offset))

    texts = for i <- 1..n//2, do: Integer.to_string(i)

    {:ok, doc} = XML.decode(xml)
    {:ok, query} = XPath.compile(@query)
    {:ok, plan} = XMLStream.compile_xpath(@query)
    {:ok, sheet} = XSLT.compile(@sheet)
    {:ok, schema} = Schema.xml_schema(@xsd)
    {:ok, generated} = XMLInference.generate(doc)
    {:ok, inferred} = Schema.xml_schema(generated)
    :ok = Formata.validate(doc, inferred)

    output = {:ok, "<out>#{length(texts)}</out>"}
    matches = Enum.map(texts, &{:ok, &1})

    workloads = [
      {"decode", fn -> XML.decode(xml) end, {:ok, doc}},
      {"encode", fn -> XML.encode(doc) end, {:ok, xml}},
      {"xpath_raw", fn -> XML.xpath(doc, @query) end, {:ok, texts}},
      {"xpath_compiled", fn -> XML.xpath(doc, query) end, {:ok, texts}},
      {"xpath_stream", fn -> XMLStream.xpath(chunks, plan) |> Enum.to_list() end, matches},
      {"xslt_raw", fn -> XSLT.transform(doc, @sheet) end, output},
      {"xslt_compiled", fn -> XSLT.transform(doc, sheet) end, output},
      {"xsd_raw",
       fn -> with {:ok, s} <- Schema.xml_schema(@xsd), do: Formata.validate(doc, s) end, :ok},
      {"xsd_compiled", fn -> Formata.validate(doc, schema) end, :ok},
      {"c14n", fn -> XML.canonicalize(doc) end, {:ok, xml}},
      {"inference", fn -> XMLInference.generate(doc) end, {:ok, generated}}
    ]

    for {label, run, expected} <- workloads do
      samples = Task.async(fn -> measure(run, expected, iterations) end) |> Task.await(:infinity)
      {times, reductions} = Enum.unzip(samples)
      {median, p95} = stats(times)
      {red_median, red_p95} = stats(reductions)
      IO.puts("#{n}\t#{bytes}\t#{label}\t#{us(median)}\t#{us(p95)}\t#{red_median}\t#{red_p95}")
    end
  end

  defp measure(run, expected, iterations) do
    for _ <- 1..@warmup, do: ^expected = run.()

    for _ <- 1..iterations do
      {:reductions, before} = Process.info(self(), :reductions)
      start = System.monotonic_time()
      result = run.()
      elapsed = System.monotonic_time() - start
      {:reductions, final} = Process.info(self(), :reductions)
      ^expected = result
      {System.convert_time_unit(elapsed, :native, :nanosecond), final - before}
    end
  end

  defp stats(values) do
    sorted = Enum.sort(values)
    n = length(sorted)
    median = (Enum.at(sorted, div(n - 1, 2)) + Enum.at(sorted, div(n, 2))) / 2
    {round(median), Enum.at(sorted, ceil(n * 0.95) - 1)}
  end

  defp us(ns), do: :erlang.float_to_binary(ns / 1_000, decimals: 2)
end

XMLBench.run(System.argv())
