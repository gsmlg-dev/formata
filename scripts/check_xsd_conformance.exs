# Optional, offline XSD 1.0 regression checks. See docs/xsd-conformance.md.
defmodule XSDConformance do
  alias Formata.{Error, Schema, XML}

  @sha256 "902176b25e4111cf96b08663107521a4992e8ea67aad6b815592a6a5b4b9ea06"
  @selection "dd8e650573dd5c605f12ab588923113cd25a7bac7ca2709bd422aea9a2cee161"
  @base "https://suite.invalid/xmlschema2006-11-06/"
  @catalogs ~w(
    sunMeta/CType.testSet sunMeta/IdConstrDefs.testSet
    sunMeta/Schema.testSet sunMeta/Wildcard.testSet
    msMeta/ComplexType_w3c.xml msMeta/IdentityConstraint_w3c.xml
    msMeta/Schema_w3c.xml msMeta/Wildcards_w3c.xml
  )
  @ns "http://www.w3.org/XML/2004/xml-schema-test-suite/"
  @href {"http://www.w3.org/1999/xlink", "href"}
  @baseline Path.join(__DIR__, "fixtures/xsd-gaps.txt")

  # Only reviewed XSD diagnostics can establish invalidity. This excludes
  # malformed XML (including parse errors remapped to :schema), unavailable
  # dependencies, unsupported features, resource limits and unknown codes.
  @schema_errors ~w(
    ambiguous_content duplicate_declaration invalid_derivation
    invalid_identity_constraint invalid_identity_xpath invalid_import
    invalid_name invalid_schema missing_attribute namespace_mismatch
    namespace_not_imported unresolved_reference
  )a
  @instance_errors ~w(
    abstract_type duplicate_key duplicate_unique fixed invalid_identity_field
    invalid_xsi_type missing_element missing_key multiple_identity_fields
    required type unexpected_attribute unexpected_element unexpected_text
    unknown_element unresolved_idref unresolved_keyref
  )a

  def run(args) do
    {opts, paths} = OptionParser.parse!(args, strict: [strict: :boolean, list: :boolean])

    unless length(paths) == 1,
      do: raise("Usage: check_xsd_conformance.exs [--strict] [--list] xsts-2007-06-20.tar.gz")

    [archive] = paths
    files = resources(archive)
    groups = Enum.flat_map(@catalogs, &groups(&1, files))
    verify_selection(groups)

    results = Enum.flat_map(groups, &evaluate(&1, files))
    gaps = Enum.reject(results, &match?({_, _, :pass}, &1))
    lines = Enum.sort(for {id, expected, status} <- gaps, do: "#{id} #{expected} #{status}")

    if opts[:list], do: Enum.each(lines, &IO.puts/1)

    IO.puts(:stderr, "W3C XSD 1.0       matched  accepted  rejected  unassessed  blocked")

    for kind <- [:schema, :instance], expected <- ["valid", "invalid"] do
      statuses =
        for {id, ^expected, status} <- results,
            kind(id) == kind,
            do: status |> to_string() |> String.split(":") |> hd()

      counts = Enum.frequencies(statuses)

      row =
        Enum.map_join(~w(pass accepted rejected unassessed blocked), " ", fn key ->
          counts |> Map.get(key, 0) |> to_string() |> String.pad_leading(9)
        end)

      IO.puts(:stderr, String.pad_trailing("#{kind} #{expected}", 16) <> row)
    end

    IO.puts(
      :stderr,
      "#{length(results) - length(gaps)}/#{length(results)} matched, #{length(gaps)} gaps"
    )

    baseline = @baseline |> File.read!() |> String.split("\n", trim: true)

    if lines != baseline do
      Enum.each(lines -- baseline, &IO.puts(:stderr, "+ " <> &1))
      Enum.each(baseline -- lines, &IO.puts(:stderr, "- " <> &1))
      raise "W3C XSD results changed. Review each changed test before updating the baseline."
    end

    if opts[:strict] && gaps != [], do: System.halt(1)
  end

  # No extraction on disk. Every resolver lookup is an exact key in this map,
  # even for tests containing absolute file or HTTP schema locations.
  defp resources(path) do
    # Mix may prune unused OTP applications when running without compilation.
    unless Code.ensure_loaded?(:crypto), do: Mix.ensure_application!(:crypto)
    if File.stat!(path).size != 4_367_182, do: raise("Expected W3C xsts-2007-06-20.tar.gz")
    bytes = File.read!(path)
    if digest(bytes) != @sha256, do: raise("Expected W3C xsts-2007-06-20.tar.gz")
    {:ok, files} = :erl_tar.extract({:binary, bytes}, [:compressed, :memory])

    for {path, contents} <- files,
        "xmlschema2006-11-06/" <> name <- [List.to_string(path)],
        String.starts_with?(name, ["sunData/", "msData/"]) or name in @catalogs,
        into: %{},
        do: {@base <> name, contents}
  end

  defp digest(bytes), do: :sha256 |> :crypto.hash(bytes) |> Base.encode16(case: :lower)

  defp groups(catalog, files) do
    uri = @base <> catalog
    [vendor, file] = Path.split(catalog)
    set = String.trim_trailing(vendor, "Meta") <> "." <> hd(String.split(file, ["_", "."]))
    {:ok, doc} = XML.decode(Map.fetch!(files, uri))

    for group <- nodes(doc, "testGroup"),
        [schema] <- [nodes(group, "schemaTest")],
        accepted?(schema),
        [entry] <- [nodes(schema, "schemaDocument")] do
      id = set <> "/" <> XML.attribute(group, "name")

      instances =
        for test <- nodes(group, "instanceTest"), accepted?(test) do
          [file] = nodes(test, "instanceDocument")
          check(id <> "/" <> XML.attribute(test, "name"), test, file, uri)
        end

      {check(id, schema, entry, uri), instances}
    end
  end

  defp nodes(node, name), do: XML.children(node, {@ns, name})

  defp accepted?(test) do
    [current] = nodes(test, "current")
    XML.attribute(current, "status") == "accepted"
  end

  defp check(id, test, file, uri) do
    [expected] = nodes(test, "expected")
    validity = XML.attribute(expected, "validity")
    true = validity in ["valid", "invalid"]
    {id, validity, URI.merge(uri, XML.attribute(file, @href)) |> URI.to_string()}
  end

  # Independent fingerprint of every catalog/group[/instance] and its verdict.
  # A broken catalog filter must not silently reduce the number of tests.
  defp verify_selection(groups) do
    ids =
      for {schema, tests} <- groups,
          {id, expected, _} <- [schema | tests],
          do: "#{id} #{expected}\n"

    unless length(ids) == 2_562 and digest(Enum.sort(ids)) == @selection,
      do: raise("Unexpected XSD catalog selection")
  end

  defp evaluate({{id, expected, uri}, instances}, files) do
    resolver = fn %{uri: key} ->
      case Map.fetch(files, key) do
        :error -> {:error, :outside_catalog}
        found -> found
      end
    end

    result = Schema.xml_schema(Map.fetch!(files, uri), base_uri: uri, resolver: resolver)

    checks =
      for {name, verdict, input} <- instances do
        xml = Map.fetch!(files, input)

        case result do
          {:ok, schema} -> assess(name, verdict, Formata.validate(xml, schema))
          {:error, [_ | _]} -> {name, verdict, :blocked}
        end
      end

    [assess(id, expected, result) | checks]
  end

  defp kind(id) do
    case String.split(id, "/") do
      [_, _] -> :schema
      [_, _, _] -> :instance
    end
  end

  defp assess(id, expected, {:ok, %Schema{}}), do: assess(id, expected, :ok)
  defp assess(id, "valid", :ok), do: {id, "valid", :pass}
  defp assess(id, "invalid", :ok), do: {id, "invalid", :accepted}

  defp assess(id, expected, {:error, [%Error{kind: kind, code: code} | _]}) do
    assessed? =
      case kind(id) do
        :schema -> kind == :schema and code in @schema_errors
        :instance -> kind == :validation and code in @instance_errors
      end

    status =
      cond do
        not assessed? -> "unassessed:#{code}"
        expected == "invalid" -> :pass
        true -> "rejected:#{code}"
      end

    {id, expected, status}
  end
end

XSDConformance.run(System.argv())
