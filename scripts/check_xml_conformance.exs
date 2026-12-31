# Run via check_xml_conformance.py, which filters the pinned W3C catalogs.
[dir] = System.argv()
rows = dir |> Path.join("index") |> File.stream!()

{counts, failed} =
  Enum.reduce(rows, {%{}, 0}, fn row, {counts, failed} ->
    [file, id, expected] = row |> String.trim_trailing() |> String.split("\t")
    bytes = File.read!(Path.join(dir, file))
    result = Formata.decode(bytes, :xml)

    # Compare the complete tree (including its normalized declaration) or
    # the exact diagnostic and original byte offset at one-byte splits.
    stream_result =
      bytes
      |> :binary.bin_to_list()
      |> Stream.map(&<<&1>>)
      |> Formata.XML.Stream.decode_stream()
      |> Enum.reduce_while(%Formata.XML.Builder{}, fn
        {:ok, event}, builder -> {:cont, Formata.XML.Builder.push(builder, event)}
        {:error, _} = error, _ -> {:halt, error}
      end)

    ok =
      case {expected, result} do
        {"0", {:error, [_ | _]}} ->
          stream_result == result

        {"1", {:ok, doc}} ->
          with %Formata.XML.Builder{} <- stream_result,
               ^doc <- Formata.XML.Builder.document(stream_result),
               {:ok, encoded} <- Formata.encode(doc, :xml) do
            Formata.decode(encoded, :xml) == {:ok, doc}
          end

        _ ->
          false
      end

    if ok != true do
      IO.puts(
        "#{id} expected acceptance=#{expected}: #{inspect(result, limit: 5, printable_limit: 120)}"
      )
    end

    {Map.update(counts, expected, 1, &(&1 + 1)), failed + if(ok == true, do: 0, else: 1)}
  end)

IO.puts("W3C XML profile: #{counts["1"]} positive, #{counts["0"]} negative, #{failed} failures")
if failed > 0 or counts != %{"1" => 70, "0" => 242}, do: System.halt(1)
