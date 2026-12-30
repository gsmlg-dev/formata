# To compare releases, run this same script from each release checkout.
# MIX_ENV=test mix run --no-start bench/xml_namespaces.exs
alias Formata.XML

bindings = for i <- 1..20, into: "", do: " xmlns:n#{i}='urn:n#{i}'"
{:ok, doc} = XML.decode("<r" <> bindings <> ">" <> String.duplicate("<i/>", 3000) <> "</r>")

{:ok, sheet} =
  XML.XSLT.compile("""
  <xsl:stylesheet xmlns:xsl="http://www.w3.org/1999/XSL/Transform" version="1.0">
    <xsl:output method="text"/>
    <xsl:template match="/"><xsl:value-of select="count(r/i)"/></xsl:template>
  </xsl:stylesheet>
  """)

for _ <- 1..2, do: {:ok, "3000"} = XML.transform(doc, sheet)

samples =
  for _ <- 1..11 do
    {:reductions, before} = Process.info(self(), :reductions)
    {elapsed, {:ok, "3000"}} = :timer.tc(fn -> XML.transform(doc, sheet) end)
    {:reductions, after_run} = Process.info(self(), :reductions)
    {elapsed, after_run - before}
  end

{times, reductions} = Enum.unzip(samples)
median = fn values -> Enum.at(Enum.sort(values), 5) end
IO.puts("records\tbindings\tmedian_us\tmedian_reductions")
IO.puts("3000\t20\t#{median.(times)}\t#{median.(reductions)}")
