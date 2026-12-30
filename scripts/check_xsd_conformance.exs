# Optional, offline XSD 1.0 regression checks. See docs/xsd-conformance.md.
defmodule XSDConformance do
  alias Formata.{Error, Schema, XML}

  @sha256 "902176b25e4111cf96b08663107521a4992e8ea67aad6b815592a6a5b4b9ea06"
  @updated_sha256 "2aeff935632a3a13967fbe3d9a99a874de4bad7d9dde2987ac7adcc517b603ab"
  @updated_original "ca7e542a55405e57386ef6bc1a90ae57d0cf479c09a2a845518fd0d261bf440e"
  @updated_added "4d31ac9ed604a97588412b64165257b6f11d712bf2a6985180f694345ac63f3b"
  @updated_expanded "fd5eb5c17b1c670e75cc6bb53024f8ffa79fab9beff75992ab89a92dc0485afc"
  @updated_prefix "xsdtests-7bc3365c652a322f3d762021b3879eb92dae7e30/"
  @updated_baseline Path.join(__DIR__, "fixtures/xsd-gaps-updated.txt")
  @original_selection "dd8e650573dd5c605f12ab588923113cd25a7bac7ca2709bd422aea9a2cee161"
  @base "https://suite.invalid/xmlschema2006-11-06/"
  @original ~w(
    sunMeta/CType.testSet sunMeta/IdConstrDefs.testSet
    sunMeta/Schema.testSet sunMeta/Wildcard.testSet
    msMeta/ComplexType_w3c.xml msMeta/IdentityConstraint_w3c.xml
    msMeta/Schema_w3c.xml msMeta/Wildcards_w3c.xml
  )
  @added ~w(
    sunMeta/ElemDecl.testSet sunMeta/Notation.testSet
    msMeta/Element_w3c.xml msMeta/Notations_w3c.xml msMeta/Regex_w3c.xml
  )
  @added_selection "9e048724487ea5376b62257a9c598e7e81fdcc213b542289eb2aa35e13e227f5"
  @expanded ~w(
    nistMeta/NISTXMLSchemaDatatypes.testSet
    sunMeta/suntest.testSet sunMeta/AGroupDef.testSet sunMeta/AttrDecl.testSet
    sunMeta/AttrUse.testSet sunMeta/MGroup.testSet sunMeta/MGroupDef.testSet
    sunMeta/SType.testSet msMeta/Additional_w3c.xml msMeta/Annotations_w3c.xml
    msMeta/AttributeGroup_w3c.xml msMeta/Attribute_w3c.xml msMeta/DataTypes_w3c.xml
    msMeta/Errata10_w3c.xml msMeta/Group_w3c.xml msMeta/ModelGroups_w3c.xml
    msMeta/Particles_w3c.xml msMeta/SimpleType_w3c.xml
  )
  @expanded_selection "34233f2f45914a7e9a46b647579b3153e5db327c78f66fe9b257f399a8d84187"
  @catalogs @original ++ @added ++ @expanded
  @ns "http://www.w3.org/XML/2004/xml-schema-test-suite/"
  @href {"http://www.w3.org/1999/xlink", "href"}
  @baseline Path.join(__DIR__, "fixtures/xsd-gaps.txt")
  @legacy_baseline Path.join(__DIR__, "fixtures/xsd-gaps-legacy.txt")

  # Only reviewed XSD diagnostics can establish invalidity. This excludes
  # malformed XML (including parse errors remapped to :schema), unavailable
  # dependencies, unsupported features, resource limits and unknown codes.
  @schema_errors ~w(
    ambiguous_content duplicate_declaration invalid_derivation
    invalid_identity_constraint invalid_identity_xpath invalid_import
    invalid_name invalid_schema missing_attribute namespace_mismatch
    namespace_not_imported unresolved_reference invalid_pattern invalid_qname
    pattern reference_cycle type invalid_type inconsistent_declaration invalid_facet
  )a
  @instance_errors ~w(
    abstract_element abstract_type duplicate_id duplicate_key duplicate_unique fixed invalid_identity_field
    invalid_xsi_type missing_element missing_key multiple_identity_fields
    max_exclusive min_inclusive nil_content not_nillable pattern required type unexpected_attribute unexpected_element unexpected_text
    unknown_element unresolved_idref unresolved_keyref multiple_id_attributes prohibited
    enumeration length min_length max_length min_exclusive max_inclusive total_digits fraction_digits
  )a

  def run(args) do
    {opts, paths} =
      OptionParser.parse!(args,
        strict: [strict: :boolean, list: :boolean, legacy: :boolean, updated: :boolean]
      )

    unless length(paths) == 1 and !(opts[:updated] && opts[:legacy]),
      do:
        raise(
          "Usage: check_xsd_conformance.exs [--strict] [--legacy | --updated] [--list] suite.tar.gz"
        )

    [archive] = paths

    {mode, file} =
      cond do
        opts[:updated] -> {:updated, @updated_baseline}
        opts[:legacy] -> {:legacy, @legacy_baseline}
        true -> {:standard, @baseline}
      end

    files = resources(archive, mode)
    IO.puts(:stderr, "XSD profile: #{mode}")

    profiles =
      if mode == :updated do
        [
          {"Revised 0.9 catalogs", @original, 2_558, @updated_original},
          {"Revised 0.10 additions", @added, 5_104, @updated_added},
          {"Revised 0.12 additions", @expanded, 31_238, @updated_expanded}
        ]
      else
        [
          {"0.9 catalogs", @original, 2_562, @original_selection},
          {"0.10 additions", @added, 4_572, @added_selection},
          {"0.12 additions", @expanded, 31_192, @expanded_selection}
        ]
      end

    results = Enum.flat_map(profiles, &run_profile(&1, files, mode))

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

    baseline = file |> File.read!() |> String.split("\n", trim: true)

    if lines != baseline do
      Enum.each(lines -- baseline, &IO.puts(:stderr, "+ " <> &1))
      Enum.each(baseline -- lines, &IO.puts(:stderr, "- " <> &1))
      raise "W3C XSD results changed. Review each changed test before updating the baseline."
    end

    if opts[:strict] && gaps != [], do: System.halt(1)
  end

  defp run_profile({name, catalogs, count, fingerprint}, files, mode) do
    # Discard fixture paths and parsed groups as each batch finishes.
    # Keep only the result triples needed for the fingerprint and reports.
    results =
      catalogs
      |> Stream.flat_map(&groups(&1, files, mode))
      |> Stream.chunk_every(512)
      |> Enum.flat_map(fn groups ->
        :erlang.garbage_collect()
        Enum.flat_map(groups, &evaluate(&1, files, mode))
      end)

    verify_selection(results, count, fingerprint)
    matched = Enum.count(results, &match?({_, _, :pass}, &1))
    IO.puts(:stderr, "#{name}  #{matched}/#{length(results)} matched")
    results
  end

  # No extraction on disk. All location lookups use exact keys, including
  # absolute file or HTTP schema locations. No network requests are made.
  defp resources(path, mode) do
    # Mix may prune unused OTP applications when running without compilation.
    unless Code.ensure_loaded?(:crypto), do: Mix.ensure_application!(:crypto)

    {size, hash} =
      if mode == :updated, do: {4_623_284, @updated_sha256}, else: {4_367_182, @sha256}

    if File.stat!(path).size != size, do: raise("Wrong W3C archive for profile #{mode}")
    bytes = File.read!(path)
    if digest(bytes) != hash, do: raise("Wrong W3C checksum for profile #{mode}")
    # Keep archive entries off the evaluator's process heap. In particular
    # GC of a large test instance should not copy the catalog index.
    files = :ets.new(:xsd_fixtures, [:set, :private])
    z = :zlib.open()

    try do
      :ok = :zlib.inflateInit(z, 31)
      ^files = inflate(z, bytes, {"", nil, files})
      :ok = :zlib.inflateEnd(z)
      files
    after
      :zlib.close(z)
    end
  end

  # The original tar uses GNU long names. The revised tar uses ustar
  # prefixes and a global pax comment. Consume complete records in chunks
  # to avoid retaining the entire uncompressed suite in memory.
  defp inflate(z, data, state) do
    {status, chunks} = :zlib.safeInflate(z, data)
    {buffer, name, files} = state
    next = records(IO.iodata_to_binary([buffer, chunks]), name, files)

    case {status, next} do
      {:continue, _} -> inflate(z, "", next)
      {:finished, {"", nil, result}} -> result
    end
  end

  defp records(<<0::4096, rest::binary>>, nil, files), do: records(rest, nil, files)

  defp records(
         <<raw::binary-size(100), _::binary-size(24), size::binary-size(12), _::binary-size(20),
           kind, _::binary-size(188), prefix::binary-size(155), _::binary-size(12), rest::binary>> =
           buffer,
         name,
         files
       ) do
    length = size |> field() |> String.to_integer(8)
    padding = rem(512 - rem(length, 512), 512)

    case rest do
      <<body::binary-size(^length), _::binary-size(^padding), tail::binary>> ->
        case kind do
          type when type in [?g, ?5] ->
            records(tail, nil, files)

          ?L ->
            records(tail, field(body), files)

          ?0 ->
            path =
              if field(prefix) == "", do: field(raw), else: field(prefix) <> "/" <> field(raw)

            records(tail, nil, keep(files, name || path, body))
        end

      _ ->
        {buffer, name, files}
    end
  end

  defp records(buffer, name, files), do: {buffer, name, files}

  defp field(bytes), do: hd(:binary.split(bytes, <<0>>))

  defp keep(files, @updated_prefix <> name, contents), do: store(files, name, contents)
  defp keep(files, "xmlschema2006-11-06/" <> name, contents), do: store(files, name, contents)

  defp store(files, name, contents) do
    if String.starts_with?(name, ["sunData/", "msData/", "nistData/"]) or name in @catalogs,
      do: :ets.insert(files, {@base <> name, :binary.copy(contents)})

    files
  end

  defp fetch!(files, key), do: :ets.lookup_element(files, key, 2)

  defp digest(bytes), do: :sha256 |> :crypto.hash(bytes) |> Base.encode16(case: :lower)

  defp groups(catalog, files, mode) do
    uri = @base <> catalog
    [vendor, file] = Path.split(catalog)
    set = String.trim_trailing(vendor, "Meta") <> "." <> hd(String.split(file, ["_", "."]))
    content = fetch!(files, uri)

    Stream.flat_map(catalog_groups(content), fn group ->
      for [schema] <- [nodes(group, "schemaTest")],
          expected = verdict(schema, mode),
          [entry] <- [nodes(schema, "schemaDocument")] do
        id = set <> "/" <> XML.attribute(group, "name")

        instances =
          for test <- nodes(group, "instanceTest"), result = verdict(test, mode) do
            [file] = nodes(test, "instanceDocument")
            check(id <> "/" <> XML.attribute(test, "name"), result, file, uri)
          end

        {check(id, expected, entry, uri), instances}
      end
    end)
  end

  defp events(content) do
    chunks =
      Stream.unfold(content, fn
        "" -> nil
        <<chunk::binary-size(16_384), rest::binary>> -> {chunk, rest}
        rest -> {rest, ""}
      end)

    XML.Stream.decode_stream(chunks, max_nodes: 500_000, max_attributes: 2_048)
  end

  # The NIST catalog is 9 MiB and has over 23,000 verdicts. Retain
  # one group at a time, including independent namespace declarations.
  defp catalog_groups(content) do
    content
    |> events()
    |> Stream.transform(nil, fn
      {:ok, {:start_element, %{name: %{uri: @ns, local: "testGroup"}}} = start}, nil ->
        {[], XML.Builder.push(%XML.Builder{}, start)}

      {:ok, _}, nil ->
        {[], nil}

      {:ok, event}, builder ->
        case XML.Builder.push(builder, event) do
          %{stack: [], root: group} -> {[group], nil}
          pending -> {[], pending}
        end

      {:error, errors}, _ ->
        raise "Invalid W3C test catalog: #{inspect(errors)}"
    end)
  end

  defp nodes(node, name), do: XML.children(node, {@ns, name})

  # A test and each expected result can carry separate version constraints.
  # The maintained catalogs give two outcomes for Unicode-sensitive regexes.
  defp verdict(test, :updated) do
    with [current] <- nodes(test, "current"),
         true <- XML.attribute(current, "status") in ["accepted", "stable"],
         true <- XML.attribute(test, "version") in [nil, "1.0"],
         [expected] <-
           Enum.filter(
             nodes(test, "expected"),
             &(XML.attribute(&1, "version") in [nil, "1.0", "Unicode_6.0.0"])
           ),
         validity when validity in ["valid", "invalid"] <- XML.attribute(expected, "validity") do
      validity
    else
      _ -> nil
    end
  end

  defp verdict(test, _) do
    [current] = nodes(test, "current")

    if XML.attribute(current, "status") == "accepted" do
      [expected] = nodes(test, "expected")
      validity = XML.attribute(expected, "validity")
      true = validity in ["valid", "invalid"]
      validity
    end
  end

  defp check(id, validity, file, uri) do
    {id, validity, URI.merge(uri, XML.attribute(file, @href)) |> URI.to_string()}
  end

  # Independent fingerprint of every catalog/group[/instance] and its verdict.
  # A broken catalog filter must not silently reduce the number of tests.
  defp verify_selection(results, count, fingerprint) do
    ids = for {id, expected, _} <- results, do: "#{id} #{expected}\n"

    unless length(ids) == count and digest(Enum.sort(ids)) == fingerprint,
      do: raise("Unexpected XSD catalog selection")
  end

  defp evaluate({{id, expected, uri}, instances}, files, mode) do
    # Missing catalog entries must never make an unresolved reference
    # look like a successful rejection of an intentionally invalid schema.
    :ets.delete(files, :missing)

    resolver = fn
      %{kind: :import, namespace: "http://www.w3.org/XML/1998/namespace", location: nil}
      when mode == :updated ->
        {:ok, Schema.XMLSchema.xml_namespace_schema()}

      %{uri: key} ->
        case :ets.lookup(files, key) do
          [] when mode in [:legacy, :updated] ->
            :ets.insert(files, {:missing, true})
            :unavailable

          [] ->
            {:error, :outside_catalog}

          [{^key, source}] ->
            {:ok, source}
        end
    end

    # The largest regex fixtures produce over 100,000 XML nodes. Reclaim
    # earlier trees before decoding another large document.
    if Enum.any?(instances, fn {_, _, input} -> byte_size(fetch!(files, input)) > 100_000 end),
      do: :erlang.garbage_collect()

    opts = [
      base_uri: uri,
      resolver: resolver,
      lexical_mode: if(mode == :legacy, do: :legacy, else: :standard)
    ]

    source = fetch!(files, uri)
    result = Schema.xml_schema(source, opts)

    checks =
      for {name, verdict, input} <- instances do
        xml = fetch!(files, input)

        instance_schema =
          if mode in [:legacy, :updated] and match?({:ok, _}, result) do
            case supplements(xml, input, uri, files) do
              [] -> result
              locations -> Schema.xml_schema(source, [schema_locations: locations] ++ opts)
            end
          else
            result
          end

        case instance_schema do
          {:ok, schema} ->
            assess(
              name,
              verdict,
              Formata.validate(xml, schema,
                max_nodes: 120_000,
                max_attributes: 2_048,
                allow_xsi_type_root: mode in [:legacy, :updated]
              )
            )

          {:error, [_ | _]} ->
            {name, verdict, :blocked}
        end
      end

    verdict =
      if :ets.member(files, :missing) and
           match?({:error, [%Error{code: :unresolved_reference} | _]}, result) do
        {id, expected, "unassessed:unresolved_reference"}
      else
        assess(id, expected, result)
      end

    [verdict | checks]
  end

  # The legacy and revised profiles consult root location hints.
  # The trusted, checksum-pinned archive is the entire allowlist.
  defp supplements(xml, input, uri, files) do
    root =
      Enum.find_value(events(xml), fn
        {:ok, {:start_element, node}} -> node
        _ -> nil
      end)

    if root do
      xsi = "http://www.w3.org/2001/XMLSchema-instance"
      hints = XML.attribute(root, {xsi, "schemaLocation"}) || ""
      other = XML.attribute(root, {xsi, "noNamespaceSchemaLocation"})
      pairs = hints |> String.split() |> Enum.chunk_every(2, 2, :discard)
      pairs = if other, do: [[nil, String.trim(other)] | pairs], else: pairs

      for [ns, ref] <- pairs,
          key = URI.merge(input, ref) |> to_string(),
          key != uri,
          :ets.member(files, key),
          do: {ns, key}
    else
      []
    end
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
