# MIX_ENV=test mix run --no-start bench/xpath.exs
# Run from a previous release with the same file for a direct comparison.
defmodule XPathBenchmark do
  alias Formata.XML
  alias Formata.XML.XPath

  def run do
    count = 1_000
    items = for i <- 1..count, into: "", do: "<i n='#{i}'><p:v>1</p:v></i>"
    {:ok, doc} = XML.decode("<r xmlns:p='urn:p' xmlns:q='urn:q'>#{items}</r>")

    IO.puts("Elixir #{System.version()} / OTP #{System.otp_release()} / #{count} records")
    IO.puts("mode\toperation\tmedian_us\tmedian_reductions")

    sources =
      if Code.ensure_loaded?(XPath) and function_exported?(XPath, :prepare, 2) do
        {:ok, ctx} = apply(XPath, :prepare, [doc, []])

        measure(:prepare, "build index", fn ->
          {:ok, _} = apply(XPath, :prepare, [doc, []])
          :ok
        end)

        [direct: doc, prepared: ctx]
      else
        [direct: doc]
      end

    for {expr, expected} <- [
          {"count(//p:v)", count * 1.0},
          {"sum(//i/@n)", count * (count + 1) / 2},
          {"count(//i/namespace::q)", count * 1.0},
          {"count(/r/i/preceding-sibling::i[1])", count - 1.0}
        ] do
      {:ok, query} = XPath.compile(expr, namespaces: %{"p" => "urn:p"})

      for {mode, source} <- sources do
        measure(mode, expr, fn ->
          {:ok, ^expected} = XML.xpath(source, query)
          :ok
        end)
      end
    end
  end

  defp measure(mode, name, fun) do
    for _ <- 1..2, do: fun.()

    results =
      for _ <- 1..9 do
        :erlang.garbage_collect()
        {:reductions, before} = Process.info(self(), :reductions)
        {elapsed, :ok} = :timer.tc(fun)
        {:reductions, after_run} = Process.info(self(), :reductions)
        {elapsed, after_run - before}
      end

    {times, reductions} = Enum.unzip(results)
    median = fn values -> Enum.at(Enum.sort(values), 4) end
    IO.puts("#{mode}\t#{name}\t#{median.(times)}\t#{median.(reductions)}")
  end
end

XPathBenchmark.run()
