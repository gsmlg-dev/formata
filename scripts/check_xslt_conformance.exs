# Offline Apache Xalan 1.0 comparison. See docs/xslt.md for the archive.
defmodule XSLTConformance do
  alias Formata.XML
  alias Formata.XML.{CDATA, Document, Element, XSLT}

  @sha "5120be9b3704a724ff0205b750d3cb409b62869b"
  @base "xalan-test-#{@sha}/tests/"
  @digest "698476b3c9ef8f15b75924a9e43126d8ae9841d23cf0af904eeeb79d62d348dc"
  @baseline Path.join(__DIR__, "fixtures/xslt-gaps.txt")
  @defaults Path.join(__DIR__, "fixtures/xslt-default-gaps.txt")
  @internal Path.join(__DIR__, "fixtures/xslt-internal-dtd.txt")
  @xalan [compatibility: :xalan, allow_disable_output_escaping: true]

  def run(argv) do
    {opts, [path]} =
      OptionParser.parse!(argv,
        strict: [list: :boolean, strict: :boolean, defaults: :boolean, internal_dtd: :boolean]
      )

    unless Code.ensure_loaded?(:crypto), do: Mix.ensure_application!(:crypto)
    bytes = File.read!(path)

    unless Base.encode16(:crypto.hash(:sha256, bytes), case: :lower) == @digest,
      do: raise("expected Apache Xalan test archive at #{@sha}")

    {:ok, files} =
      :zip.extract(bytes, [
        :memory,
        file_filter: fn entry ->
          String.starts_with?(List.to_string(elem(entry, 1)), @base <> "conf")
        end
      ])

    catalog =
      for {path, data} <- files,
          @base <> key <- [List.to_string(path)],
          into: %{},
          do: {key, data}

    tests =
      for {"conf-gold/" <> path, expected} <- catalog,
          String.ends_with?(path, ".out"),
          name = String.trim_trailing(path, ".out"),
          Map.has_key?(catalog, "conf/" <> name <> ".xsl"),
          Map.has_key?(catalog, "conf/" <> name <> ".xml"),
          do: {name, expected}

    unless length(tests) == 1690, do: raise("unexpected catalog")

    tests = Enum.sort(tests)
    xml = if opts[:internal_dtd], do: [dtd: :internal], else: []
    suffix = if opts[:internal_dtd], do: " + internal DTD", else: ""
    defaults = compare(tests, catalog, xml, "Default" <> suffix)
    gaps = compare(tests, catalog, @xalan ++ xml, "Xalan compatibility" <> suffix)
    check_decimal_errors(catalog, xml)
    check_document_errors(catalog, xml)
    selected = if opts[:defaults], do: defaults, else: gaps
    if opts[:list], do: Enum.each(selected, &IO.puts/1)
    verify(gaps, @baseline, xml)
    verify(defaults, @defaults, xml)
    if opts[:strict] && selected != [], do: System.halt(1)
  end

  defp compare(tests, catalog, options, label) do
    gaps =
      for {name, expected} <- tests,
          result = check(name, expected, catalog, options),
          result != :pass,
          do: "#{name} #{result}"

    IO.puts(
      :stderr,
      "#{label}: #{length(tests) - length(gaps)}/#{length(tests)} matched, #{length(gaps)} gaps"
    )

    gaps
  end

  # Opt-in results replace only cases blocked by DOCTYPE. Require an explicit
  # outcome for each such case, even if the new outcome is a pass.
  defp baseline(path, []), do: File.read!(path) |> String.split("\n", trim: true)

  defp baseline(path, dtd: :internal) do
    original = baseline(path, [])

    updates =
      for line <- baseline(@internal, []) do
        [name, result] = String.split(line, " ")
        {name, result}
      end

    unless Enum.map(updates, fn {name, _} -> name <> " unsupported:doctype" end) ==
             Enum.filter(original, &String.ends_with?(&1, " unsupported:doctype")),
           do: raise("expected a reviewed internal DTD result for each blocked case")

    outcomes = Map.new(updates)

    for line <- original,
        [name, result] = String.split(line, " "),
        expected = Map.get(outcomes, name, result),
        expected != "pass",
        do: "#{name} #{expected}"
  end

  defp verify(gaps, path, xml) do
    baseline = baseline(path, xml)

    if gaps != baseline do
      Enum.each(gaps -- baseline, &IO.puts(:stderr, "+ " <> &1))
      Enum.each(baseline -- gaps, &IO.puts(:stderr, "- " <> &1))
      raise "XSLT results changed, review #{Path.basename(path)}"
    end
  end

  # Check the expected diagnostic, so an unrelated parser failure or
  # missing input cannot accidentally count as a rejected pattern.
  defp check_decimal_errors(catalog, xml) do
    for number <- 1..30 do
      suffix = String.pad_leading(Integer.to_string(number), 2, "0")
      base = "conferr/numberformaterr/numberformaterr" <> suffix
      sheet = Map.fetch!(catalog, base <> ".xsl")
      input = Map.fetch!(catalog, base <> ".xml")

      code =
        cond do
          number in [4, 30] -> :unsupported_feature
          number == 3 -> :invalid_stylesheet
          number in [28, 29] -> :invalid_arity
          number in 6..10 or number in 18..27 -> :invalid_number_format
          true -> :invalid_decimal_format
        end

      case XSLT.transform(input, sheet, xml) do
        {:error, [%{code: ^code}]} -> :ok
        other -> raise "#{base}: expected #{code}, got #{inspect(other, limit: 5)}"
      end
    end

    IO.puts(:stderr, "30/30 decimal-format error cases rejected as expected")
  end

  defp check_document_errors(catalog, xml) do
    cases = [
      {"mdocserr/mdocserr01", :resolution_failed},
      {"mdocserr/mdocserr02", :invalid_arity},
      {"mdocserr/mdocserr03", :invalid_arity},
      {"mdocserr/mdocserr04", :invalid_stylesheet},
      {"matcherr/matcherr06", :invalid_pattern}
    ]

    for {name, code} <- cases do
      case transform(catalog, "conferr/", name, xml) do
        {:error, [%{code: ^code}]} -> :ok
        other -> raise "#{name}: expected #{code}, got #{inspect(other, limit: 5)}"
      end
    end

    IO.puts(:stderr, "5/5 document-related error cases rejected as expected")
  end

  # Both resolvers can see only fixtures in their own input suite. URI
  # lookup is an exact map fetch, never a filesystem or network request.
  defp transform(catalog, suite, name, options) do
    base = suite <> name
    sheet = base <> ".xsl"
    source = base <> ".xml"

    resolver = fn %{uri: uri} ->
      case String.starts_with?(uri, suite) && Map.fetch(catalog, uri) do
        {:ok, data} -> {:ok, data}
        _ -> {:error, :missing}
      end
    end

    with {:ok, p} <-
           XSLT.compile(
             Map.fetch!(catalog, sheet),
             [resolver: resolver, base_uri: sheet] ++ options
           ),
         {:ok, result} <-
           XSLT.transform(
             Map.fetch!(catalog, source),
             p,
             [
               params: params(Map.get(catalog, base <> ".param", "")),
               source_uri: source,
               document_resolver: resolver,
               max_external_documents: 16,
               max_external_bytes: 1_048_576
             ] ++ Keyword.take(options, [:dtd])
           ) do
      {:ok, result, p.program.output["method"]}
    end
  end

  # The archived sort tests supply language parameters outside the XSL.
  defp params(bytes) do
    for line <- String.split(bytes, "\n"),
        line = String.trim(line),
        line != "",
        not String.starts_with?(line, "#"),
        into: %{} do
      [key, value] = String.split(line, "=", parts: 2)
      {String.trim(key), String.trim(value)}
    end
  end

  defp check(name, expected, catalog, options) do
    with {:ok, result, method} <- transform(catalog, "conf/", name, options) do
      cond do
        expected == result -> :pass
        method in ["text", "html"] -> :serialization
        true -> compare_xml(expected, result, method)
      end
    else
      {:error, [e | _]} -> "#{e.kind}:#{e.code}"
    end
  rescue
    error ->
      reraise RuntimeError, [message: "#{name}: #{Exception.message(error)}"], __STACKTRACE__
  end

  # Parsing normalizes declarations to UTF-8. Check the original wire
  # encoding before comparing trees, so even an ASCII-only result cannot
  # silently lose its requested Latin-1 or US-ASCII encoding.
  defp wire_encoding(<<0xFF, 0xFE, _::binary>>), do: :utf16le
  defp wire_encoding(<<0xFE, 0xFF, _::binary>>), do: :utf16be
  defp wire_encoding(<<0, ?<, _::binary>>), do: :utf16be_no_bom
  defp wire_encoding(<<?<, 0, _::binary>>), do: :utf16le_no_bom

  defp wire_encoding(bytes) do
    case Regex.run(~r/\A<\?xml\s+[^?]*\sencoding\s*=\s*["']([^"']+)["']/, bytes) do
      [_, name] -> String.upcase(name, :ascii)
      nil -> "UTF-8"
    end
  end

  defp compare_xml(expected, result, method) do
    with true <- wire_encoding(expected) == wire_encoding(result),
         {:ok, a} <- XML.decode(expected),
         {:ok, b} <- XML.decode(result) do
      cond do
        !method and is_nil(b.root.name.uri) and
            String.downcase(b.root.name.local, :ascii) == "html" ->
          :serialization

        tree(a) == tree(b) ->
          :pass

        true ->
          :different
      end
    else
      _ -> :serialization
    end
  end

  # Attribute order, redundant namespace declarations, prefix spelling
  # and CDATA boundaries are serialization details for XML results.
  defp tree(%Document{} = d), do: {d.prolog, tree(d.root), d.epilog}

  defp tree(%Element{name: n, attributes: attrs, children: nodes}) do
    values = Map.new(attrs, &{{&1.name.uri, &1.name.local}, &1.value})

    children =
      nodes
      |> Enum.map(&tree/1)
      |> Enum.chunk_by(&is_binary/1)
      |> Enum.flat_map(fn
        [s | _] = run when is_binary(s) -> [IO.iodata_to_binary(run)]
        run -> run
      end)

    {n.uri, n.local, values, children}
  end

  defp tree(%CDATA{value: s}), do: s
  defp tree(other), do: other
end

XSLTConformance.run(System.argv())
