# Run via check_xml_dtd_conformance.py. W3C labels specify well-formedness.
# Python's ElementTree supplies a separate semantic oracle for accepted inputs.
defmodule DTDConformance do
  alias Formata.XML
  alias Formata.XML.{Builder, CDATA, Element, Name}

  @expected %{"valid" => 550, "invalid" => 66, "not-wf" => 541}
  @options [dtd: :internal]

  # The Fifth Edition accepts a 1.7 declaration. Formata's XML parser
  # currently supports only version="1.0", independently of the DTD profile.
  @gaps [{"x-rmt-008b", {:unsupported, :unsupported_version}}]

  def run(dir) do
    cases = dir |> Path.join("index") |> File.stream!() |> Enum.map(&JSON.decode!/1)
    counts = Enum.frequencies_by(cases, &Enum.at(&1, 2))
    if counts != @expected, do: raise("unexpected W3C XML DTD selection: #{inspect(counts)}")

    gaps =
      for [file, id, kind, expected] <- cases,
          bytes = File.read!(Path.join(dir, file)),
          result = check(bytes, expected),
          result != :ok do
        IO.puts("#{id} (#{kind}): #{inspect(result, limit: 9, printable_limit: 90)}")
        {id, result}
      end

    IO.puts(
      "W3C XML internal DTD: #{counts["valid"]} valid, " <>
        "#{counts["invalid"]} well-formed but invalid, #{counts["not-wf"]} malformed, " <>
        "#{length(cases) - length(gaps)}/#{length(cases)} matched"
    )

    # A newly passing case also requires reviewing and removing its gap.
    if gaps != @gaps, do: raise("W3C XML internal DTD results changed")
  end

  defp check(bytes, expected) do
    result = XML.decode(bytes, @options)

    case streamed(bytes) do
      ^result -> verify(result, expected, bytes)
      other -> {:chunk_mismatch, result, other}
    end
  end

  defp streamed(bytes) do
    bytes
    |> :binary.bin_to_list()
    |> Stream.map(&<<&1>>)
    |> XML.Stream.decode_stream(@options)
    |> Enum.reduce_while(%Builder{}, fn
      {:ok, event}, builder -> {:cont, Builder.push(builder, event)}
      {:error, _} = error, _ -> {:halt, error}
    end)
    |> case do
      %Builder{} = builder -> {:ok, Builder.document(builder)}
      error -> error
    end
  end

  defp verify({:error, [%{kind: :parse, code: code}]}, nil, _) when code != :limit_exceeded,
    do: :ok

  defp verify({:ok, _}, nil, _), do: :unexpected_acceptance

  defp verify({:ok, doc}, expected, bytes) do
    actual = [doc.doctype && doc.doctype.name, element(doc.root)]
    expanded = %{doc | doctype: nil}

    with ^expected <- actual,
         :ok <- check_default(XML.decode(bytes), doc),
         {:ok, output} <- XML.encode(doc),
         {:ok, ^expanded} <- XML.decode(output) do
      :ok
    else
      ^actual -> {:tree_mismatch, expected, actual}
      :default_mismatch -> :default_mismatch
      error -> {:round_trip_mismatch, error}
    end
  end

  defp verify({:error, [%{kind: kind, code: code}]}, _, _), do: {kind, code}

  # Enabling the internal profile must be an explicit decision per input.
  defp check_default({:ok, doc}, %{doctype: nil} = doc), do: :ok
  defp check_default({:error, [%{code: :doctype}]}, %{doctype: %XML.DTD.AST{}}), do: :ok
  defp check_default(_, _), do: :default_mismatch

  defp element(node) do
    attrs = Map.new(node.attributes, &{name(&1.name), &1.value})
    children = Enum.reduce(node.children, [], &child/2)
    [name(node.name), attrs, Enum.reverse(children)]
  end

  defp name(%Name{uri: nil, local: local}), do: local
  defp name(%Name{uri: uri, local: local}), do: "{#{uri}}#{local}"

  defp child(%Element{} = node, acc), do: [element(node) | acc]
  defp child(%CDATA{value: text}, acc), do: child(text, acc)
  defp child("", acc), do: acc

  defp child(text, [prev | rest]) when is_binary(text) and is_binary(prev),
    do: [prev <> text | rest]

  defp child(text, acc) when is_binary(text), do: [text | acc]
  defp child(_, acc), do: acc
end

[dir] = System.argv()
DTDConformance.run(dir)
