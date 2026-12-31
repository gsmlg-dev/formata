# Offline XPath regression catalog. See docs/xpath.md for the archive
# and the differences between the libxml2 dump format and XPath 1.0.
defmodule XPathConformance do
  alias Formata.XML
  alias Formata.XML.{Attribute, Comment, Document, Element, ProcessingInstruction, XPath}
  alias Formata.XML.XPath.Namespace

  @root "libxml2-2.14.6/"
  @sha256 "0874da74070cc297ca966db5db4d43c208f0303ecddddb7bc2457b2044f1983f"

  def run(path) do
    unless Code.ensure_loaded?(:crypto), do: Mix.ensure_application!(:crypto)
    bytes = File.read!(path)

    unless Base.encode16(:crypto.hash(:sha256, bytes), case: :lower) == @sha256,
      do: raise("expected the pinned libxml2 2.14.6 archive")

    prefixes = [@root <> "test/XPath/", @root <> "result/XPath/"]

    {:ok, files} =
      :zip.extract(bytes, [
        :memory,
        file_filter: fn entry ->
          String.starts_with?(List.to_string(elem(entry, 1)), prefixes)
        end
      ])

    catalog =
      for {name, data} <- files,
          @root <> file = List.to_string(name),
          not String.ends_with?(file, "/"),
          into: %{},
          do: {file, data}

    outcomes =
      for {"result/XPath/" <> name, dump} <- Enum.sort(catalog),
          String.starts_with?(name, ["expr/", "tests/"]) do
        contexts =
          for {source, opts} <- sources(name, catalog) do
            {:ok, prepared} = XPath.prepare(source, opts)
            {source, opts, prepared}
          end

        expressions =
          Map.fetch!(catalog, "test/XPath/" <> name)
          |> String.split("\n")
          |> Enum.map(&String.trim_trailing/1)
          |> Enum.reject(&(&1 == ""))

        blocks = String.split(dump, "\n========================\nExpression: ", trim: true)
        if length(blocks) != length(expressions), do: raise("missing results for #{name}")

        for {expr, block} <- Enum.zip(expressions, blocks) do
          [^expr, expected] = String.split(block, "\n", parts: 2)
          expected = String.trim_trailing(expected, "\n")

          results =
            for {source, opts, prepared} <- contexts do
              result = XML.xpath(source, expr, opts)
              ^result = XML.xpath(prepared, expr)
              result
            end

          [result] = Enum.uniq(results)
          check(expr, expected, result)
        end
      end

    totals = outcomes |> List.flatten() |> Enum.frequencies()
    IO.inspect(totals, label: "libxml2 XPath (direct and prepared)")

    unless totals == %{matched: 315, exponent_rejected: 10, decimal_string: 2},
      do: raise("XPath conformance results changed")
  end

  defp sources("expr/" <> _, _) do
    {:ok, doc} = XML.decode("<r/>")
    [{doc.root, []}]
  end

  defp sources("tests/" <> name, catalog) do
    [{id, xml}] =
      for {"test/XPath/docs/" <> id, xml} <- catalog, String.starts_with?(name, id), do: {id, xml}

    if id == "vid" do
      # Run the same ID cases with the original document and its internal
      # DTD, then with the previous explicit typing on a detached root.
      {:ok, doc} = XML.decode(xml, dtd: :internal)
      [_, body] = String.split(xml, "]>", parts: 2)
      {:ok, detached} = XML.decode(body)
      [{doc, []}, {detached.root, [id_attributes: ["id"]]}]
    else
      {:ok, doc} = XML.decode(xml)
      [{doc.root, []}]
    end
  end

  # libxml2 accepts exponent literals as an extension. It prints two
  # large integer strings using scientific notation. Check the exact
  # XPath 1.0 behavior separately, without counting either as a match.
  defp check(expr, expected, {:error, [%{kind: :parse, code: :syntax}]}) do
    cond do
      expected == "Object is empty (NULL)" -> :matched
      Regex.match?(~r/^\d+(\.\d+)?e-?\d+$/, expr) -> :exponent_rejected
      true -> raise "unexpected rejection of #{expr}"
    end
  end

  defp check("string(12345678901234567890)", _, {:ok, "12345678901234567168"}),
    do: :decimal_string

  defp check("string(-12345678901234567890)", _, {:ok, "-12345678901234567168"}),
    do: :decimal_string

  defp check(expr, expected, {:ok, value}) do
    if matches?(expected, value) do
      :matched
    else
      IO.puts(:stderr, "#{expr}: expected #{inspect(expected)}, got #{inspect(value, limit: 4)}")
      :different
    end
  end

  defp matches?("Object is a Boolean : " <> s, v), do: is_boolean(v) and s == to_string(v)
  defp matches?("Object is a string : " <> s, v), do: s === v
  defp matches?("Object is a number : NaN", v), do: v == :nan
  defp matches?("Object is a number : Infinity", v), do: v == :infinity
  defp matches?("Object is a number : -Infinity", v), do: v == :negative_infinity
  # The two 20-digit literals are rounded to six figures in the dump.
  defp matches?("Object is a number : 1.23457e+19", v), do: v === 1.2345678901234567e19
  defp matches?("Object is a number : -1.23457e+19", v), do: v === -1.2345678901234567e19
  defp matches?("Object is a number : " <> s, v), do: is_float(v) and Float.parse(s) == {v, ""}

  defp matches?("Object is a Node Set :\nSet contains " <> rest, nodes) when is_list(nodes) do
    [count, lines] = String.split(rest, " nodes:", parts: 2)
    # The namespace axis has implementation-defined order. Normalize
    # this one all-namespace selection and preserve all other node order.
    nodes =
      if Enum.all?(nodes, &is_struct(&1, Namespace)),
        do: Enum.sort_by(nodes, &{&1.prefix != "xml", &1.prefix}),
        else: nodes

    dump =
      nodes
      |> Enum.with_index(1)
      |> Enum.map_join(fn {node, i} ->
        "\n#{i}  " <> describe(node)
      end)

    Integer.to_string(length(nodes)) == count and
      String.replace(lines, "  CDATA_SECTION\n", "  TEXT\n") == dump
  end

  defp matches?(_, _), do: false

  defp describe(%Document{}), do: " /"
  defp describe(%Namespace{prefix: name, uri: uri}), do: "namespace #{name} href=#{uri}"

  defp describe(%Attribute{name: name, value: v}),
    do: "ATTRIBUTE #{name.local}\n    TEXT\n      content=#{v}"

  defp describe(%Element{name: name, namespaces: ns, attributes: attrs}) do
    label =
      for <<b <- name.local>>, into: "" do
        if b < 128, do: <<b>>, else: "#" <> Base.encode16(<<b>>)
      end

    bindings =
      Enum.map_join(Enum.sort(ns), fn {prefix, uri} -> "\n    namespace #{prefix} href=#{uri}" end)

    "ELEMENT " <>
      label <>
      bindings <>
      Enum.map_join(attrs, fn a ->
        "\n    ATTRIBUTE #{a.name.local}\n      TEXT\n        content=#{a.value}"
      end)
  end

  defp describe(%Comment{value: s}), do: "COMMENT\n    content=#{s}"
  defp describe(%ProcessingInstruction{target: t, data: s}), do: "PI #{t}\n    content=#{s}"

  defp describe(text) when is_binary(text),
    do: "TEXT\n    content=" <> String.replace(text, ["\t", "\n", "\r"], " ")
end

[path] = System.argv()
XPathConformance.run(path)
