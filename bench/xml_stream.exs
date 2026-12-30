# MIX_ENV=test mix run --no-start bench/xml_stream.exs [record_count ...]
# Each run uses a fresh BEAM process. Sample while reducing results, without
# retaining the input or the outputs. The periodic samples do not force GC.
defmodule XMLStreamBench do
  alias Formata.XML.Stream, as: XMLStream

  @record ~s(<i id="123456789">mixed<![CDATA[ text]]></i>)
  @batch 128
  @query "/r/i/@id"

  def run(count) when is_integer(count) and count > 0 do
    {:ok, plan} = XMLStream.compile_xpath(@query)
    bytes = byte_size(@record) * count + byte_size("<r></r>")
    batch = String.duplicate(@record, @batch)

    source =
      Stream.concat([
        ["<r>"],
        Stream.duplicate(batch, div(count, @batch)),
        [String.duplicate(@record, rem(count, @batch)), "</r>"]
      ])

    opts = [
      max_bytes: bytes,
      max_nodes: count * 3 + 1,
      max_operations: count * 8 + 8,
      max_token_bytes: 256
    ]

    {us, {^count, heap, refs}} =
      :timer.tc(fn ->
        source
        |> XMLStream.xpath(plan, opts)
        |> Enum.reduce({0, 0, 0}, fn
          {:ok, %{value: "123456789"}}, {n, heap, refs} ->
            if rem(n, @batch) == 0 do
              {:memory, mem} = Process.info(self(), :memory)
              {:binary, binaries} = Process.info(self(), :binary)
              size = Enum.reduce(binaries, 0, fn {_, s, _}, acc -> s + acc end)
              {n + 1, max(heap, mem), max(refs, size)}
            else
              {n + 1, heap, refs}
            end

          {:error, errors}, _ ->
            raise "query failed with #{inspect(errors)}"
        end)
      end)

    IO.puts("#{count}\t#{bytes}\t#{us}\t#{heap}\t#{refs}")
  end
end

counts =
  case System.argv() do
    [] -> [10_000, 100_000, 1_000_000]
    args -> Enum.map(args, &String.to_integer/1)
  end

IO.puts("records\tbytes\telapsed_us\tsampled_process_bytes\tsampled_binary_bytes")

for n <- counts do
  Task.async(fn -> XMLStreamBench.run(n) end) |> Task.await(:infinity)
end
