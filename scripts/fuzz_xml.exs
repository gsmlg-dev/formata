# MIX_ENV=test mix run --no-start scripts/fuzz_xml.exs --seed 1900 --cases 1000
unless Code.ensure_loaded?(Formata.XMLFuzz) do
  Code.require_file("../test/support/formata/xml_fuzz.ex", __DIR__)
end

{opts, []} = OptionParser.parse!(System.argv(), strict: [seed: :integer, cases: :integer])
seed = Keyword.get(opts, :seed, 1900)
cases = Keyword.get(opts, :cases, 1000)
if cases < 1, do: raise(ArgumentError, "--cases must be positive")
IO.puts("XML, XPath, XSLT, XSD and inference seed=#{seed} cases=#{cases}")
:ok = Formata.XMLFuzz.run(seed, cases)
IO.puts("All #{cases} generated documents and #{4 * cases} mutations passed")
