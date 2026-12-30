defmodule Formata.Schema.XMLSchema.Documents do
  @moduledoc false

  alias Formata.Schema.XMLSchema.{Names, Node, Redefine}
  alias Formata.XML.{Element, Namespaces}

  @xsd "http://www.w3.org/2001/XMLSchema"
  @forms ["qualified", "unqualified"]
  @directives ["include", "import", "redefine"]
  @max_location 8192

  # One resolver call per resource, one set of declarations per effective
  # namespace. The latter matters for chameleon includes. Mark before walking
  # edges so cycles and diamonds in the document graph terminate.
  def collect(root, size, limits, read) do
    uri = location(%{path: []}, nil, limits.base_uri)
    key = uri || :root
    schema = Node.read(root)

    state = %{
      sources: %{key => {schema, size}},
      seen: MapSet.new(),
      definitions: [],
      links: %{},
      changes: [],
      bytes: limits.max_bytes,
      limits: limits,
      read: read
    }

    state = visit(key, uri, schema, size, nil, nil, state)
    if length(limits.schema_locations) > limits.max_documents, do: limit(schema, :max_documents)

    state =
      Enum.reduce(limits.schema_locations, state, fn {namespace, loc}, state ->
        supplement(namespace, loc, schema, uri, state)
      end)

    Redefine.prepare(Enum.reverse(state.definitions), Enum.reverse(state.changes), state.links)
  end

  # Applications can supply additional, trusted documents for strict
  # wildcards. Preserve the primary document graph and its import scopes.
  defp supplement(namespace, loc, schema, base, state) do
    loaded? =
      Enum.any?(state.seen, fn {key, ns} ->
        ns == namespace and not match?({:unavailable, _}, state.sources[key])
      end)

    if loaded? do
      state
    else
      uri = location(schema, base, loc)
      req = %{kind: :import, namespace: namespace, base_uri: base, location: loc, uri: uri}
      load(uri, req, schema, state, false)
    end
  end

  defp visit(key, uri, schema, size, req, edge, state) do
    if schema.tag != "schema", do: invalid(schema, "expected an xs:schema root")

    Node.allow(
      schema,
      ~w(targetNamespace elementFormDefault attributeFormDefault version blockDefault finalDefault)
    )

    declared = schema.attrs["targetNamespace"]

    if declared &&
         (declared == "" or String.contains?(declared, [" ", "\t", "\n", "\r"])),
       do: invalid(schema, "invalid target namespace")

    target =
      if req && req.kind in [:include, :redefine] && is_nil(declared),
        do: req.namespace,
        else: declared

    if req && target != req.namespace do
      Node.fail(
        edge,
        :namespace_mismatch,
        "resolved schema has an incompatible target namespace",
        %{uri: uri, expected: req.namespace, actual: declared}
      )
    end

    if MapSet.member?(state.seen, {key, target}) do
      state
    else
      capacity!(state, edge || schema)
      if size > state.bytes, do: limit(edge || schema, :max_bytes)
      state = %{state | seen: MapSet.put(state.seen, {key, target}), bytes: state.bytes - size}
      ids(schema.raw, MapSet.new(), schema.path)
      {links, items} = split(Node.children(schema))
      imports = for n <- links, n.tag == "import", into: MapSet.new(), do: n.attrs["namespace"]

      ctx = %{
        source: {key, target},
        target: target,
        adopt: if(is_nil(declared), do: target),
        imports: imports,
        element_form: Node.option(schema, "elementFormDefault", @forms, "unqualified"),
        attribute_form: Node.option(schema, "attributeFormDefault", @forms, "unqualified"),
        block: Node.methods(schema, "blockDefault", ~w(extension restriction substitution), []),
        final: Node.methods(schema, "finalDefault", ~w(extension restriction list union), [])
      }

      state = Enum.reduce(links, state, &follow(Map.put(&1, :context, ctx), uri, &2))

      defs =
        Enum.reduce(items, state.definitions, fn item, acc ->
          [Map.put(item, :context, ctx) | acc]
        end)

      %{state | definitions: defs}
    end
  end

  defp split(nodes) do
    nodes =
      Enum.reject(nodes, fn
        %{tag: "annotation"} = node ->
          Node.annotation(node)
          true

        _ ->
          false
      end)

    {links, items} = Enum.split_while(nodes, &(&1.tag in @directives))

    if late = Enum.find(items, &(&1.tag in @directives)),
      do: invalid(late, "schema directives must precede declarations")

    {links, items}
  end

  defp follow(%{context: %{target: target} = ctx} = node, base, state) do
    {kind, namespace, loc} =
      case node.tag do
        "include" ->
          Node.allow(node, ["schemaLocation"])
          {:include, target, Node.get!(node, "schemaLocation")}

        "redefine" ->
          Node.allow(node, ["schemaLocation"])
          {:redefine, target, Node.get!(node, "schemaLocation")}

        "import" ->
          Node.allow(node, ["namespace", "schemaLocation"])
          ns = node.attrs["namespace"]

          if ns == target or ns == "",
            do: Node.fail(node, :invalid_import, "expected a foreign namespace")

          {:import, ns, node.attrs["schemaLocation"]}
      end

    replacements =
      if kind == :redefine do
        Redefine.children(node)
      else
        Node.empty(node)
        []
      end

    uri = location(node, base, loc)
    req = %{kind: kind, namespace: namespace, base_uri: base, location: loc, uri: uri}
    key = uri || {:namespace, namespace}

    # Collect edges before resolving individual components. A circular
    # document graph can legally redefine different names in both directions.
    child = {key, namespace}

    state =
      if kind == :import do
        state
      else
        links = Map.update(state.links, ctx.source, MapSet.new([child]), &MapSet.put(&1, child))
        %{state | links: links}
      end

    state = load(key, req, node, state, kind == :redefine and replacements == [])

    if replacements == [] do
      state
    else
      %{state | changes: [{child, replacements} | state.changes]}
    end
  end

  defp load(key, %{uri: uri, namespace: namespace} = req, node, state, optional?) do
    case Map.fetch(state.sources, key) do
      {:ok, {:unavailable, {:error, reason}}} ->
        if optional?, do: state, else: resolution_failed(node, req, reason)

      {:ok, {:unavailable, :unavailable}} ->
        if optional? or req.kind != :redefine,
          do: state,
          else: resolution_failed(node, req, :unavailable)

      {:ok, {schema, size}} ->
        visit(key, uri, schema, size, req, node, state)

      :error ->
        capacity!(state, node)
        path = [:documents, uri || namespace || :no_namespace]
        limits = %{state.limits | max_bytes: state.bytes}

        case resolve(state.limits.resolver, req, node) do
          {:ok, source} ->
            case state.read.(source, limits) do
              {:ok, root, size} ->
                schema = Node.read(root, Namespaces.initial(), path)
                next = %{state | sources: Map.put(state.sources, key, {schema, size})}
                visit(key, uri, schema, size, req, node, next)

              {:error, [error | _]} ->
                throw({:xsd_failure, %{error | schema_path: path ++ (error.schema_path || [])}})
            end

          :unavailable when req.kind != :redefine or optional? ->
            # XSD 1.0 §§4.2.1–3. An absent resource contributes no
            # declarations. References still have to resolve in the registry.
            unavailable(state, key, namespace, :unavailable)

          :unavailable ->
            resolution_failed(node, req, :unavailable)

          {:error, reason} when optional? ->
            unavailable(state, key, namespace, {:error, reason})

          {:error, reason} ->
            resolution_failed(node, req, reason)
        end
    end
  end

  # Charge and cache a miss so repeated edges cannot bypass limits.
  defp unavailable(state, key, namespace, reason) do
    %{
      state
      | seen: MapSet.put(state.seen, {key, namespace}),
        sources: Map.put(state.sources, key, {:unavailable, reason})
    }
  end

  defp resolve(nil, _, node),
    do: Node.fail(node, :resolver_required, "schema composition requires an explicit resolver")

  defp resolve(resolver, request, node) do
    result =
      try do
        resolver.(request)
      rescue
        e -> resolution_failed(node, request, e.__struct__)
      catch
        :throw, _ -> resolution_failed(node, request, :throw)
      end

    case result do
      :unavailable ->
        :unavailable

      {status, _} when status in [:ok, :error] ->
        result

      _ ->
        Node.fail(
          node,
          :resolution_failed,
          "expected resolver to return {:ok, source}, :unavailable or {:error, reason}",
          %{request: request}
        )
    end
  end

  defp resolution_failed(node, request, reason) do
    Node.fail(node, :resolution_failed, "could not resolve schema", %{
      request: request,
      reason: reason
    })
  end

  defp location(_, _, nil), do: nil

  defp location(node, base, loc) do
    # xs:anyURI allows non-ASCII characters. Preserve existing escapes
    # and pass an ASCII URI reference to the RFC 3986 resolver.
    with true <- byte_size(loc) <= @max_location,
         loc <-
           URI.encode(loc, &(&1 in 33..126 and &1 not in [34, 60, 62, 92, 94, 96, 123, 124, 125])),
         false <- Regex.match?(~r/%(?![A-Fa-f0-9]{2})/, loc),
         true <- byte_size(loc) <= @max_location,
         %{} = ref <- :uri_string.parse(loc),
         false <- Map.has_key?(ref, :fragment),
         result when is_binary(result) and byte_size(result) <= @max_location <-
           merge(base, loc, ref) do
      result
    else
      _ ->
        Node.fail(
          node,
          :invalid_location,
          "invalid URI or unsupported fragment in schema location"
        )
    end
  end

  defp merge(_, loc, %{scheme: _}), do: :uri_string.resolve(loc, "file:///")

  defp merge(base, loc, ref) do
    # URI resolution is purely lexical. For a relative catalog key there
    # is no implicit root directory at which to discard leading "..".
    parent = :uri_string.parse(base || "")

    cond do
      Map.has_key?(parent, :scheme) ->
        :uri_string.resolve(loc, base)

      Map.has_key?(ref, :host) or Map.has_key?(parent, :host) ->
        :uri_string.resolve(loc, "file:" <> (base || "//"))
        |> without_scheme()

      ref.path == "" ->
        if Map.has_key?(ref, :query),
          do: :uri_string.recompose(Map.put(parent, :query, ref.query)),
          else: base || ""

      String.starts_with?(ref.path, "/") or String.starts_with?(parent.path, "/") ->
        :uri_string.resolve(loc, "file:" <> (base || "/"))
        |> without_scheme()

      true ->
        dir = :binary.split(parent.path, "/", [:global]) |> Enum.drop(-1)
        parts = dir ++ :binary.split(ref.path, "/", [:global])
        parts = if List.last(parts) in [".", ".."], do: parts ++ [""], else: parts
        path = Enum.reduce(parts, [], &segment/2) |> Enum.reverse() |> Enum.join("/")
        :uri_string.recompose(%{ref | path: path})
    end
  end

  defp without_scheme(uri) when is_binary(uri), do: String.replace_prefix(uri, "file:", "")
  defp without_scheme(error), do: error

  defp segment(".", acc), do: acc
  defp segment("..", [prev | rest]) when prev != "..", do: rest
  defp segment(part, acc), do: [part | acc]

  defp capacity!(state, node) do
    if MapSet.size(state.seen) >= state.limits.max_documents, do: limit(node, :max_documents)
  end

  defp limit(node, key),
    do: Node.fail(node, :limit_exceeded, "XSD #{key} exceeded", %{limit: key})

  defp invalid(node, message), do: Node.fail(node, :invalid_schema, message)

  defp ids(element, seen, path) do
    seen =
      if element.name.uri == @xsd do
        Enum.reduce(element.attributes, seen, fn
          %{name: %{uri: nil, local: "id"}, value: value}, acc ->
            id = Node.trim(value)

            if not Names.valid_ncname?(id) or MapSet.member?(acc, id),
              do: invalid(%{path: path}, "invalid or duplicate schema id")

            MapSet.put(acc, id)

          _, acc ->
            acc
        end)
      else
        seen
      end

    if element.name.local in ["documentation", "appinfo"] do
      seen
    else
      element.children
      |> Enum.with_index()
      |> Enum.reduce(seen, fn
        {%Element{} = child, i}, acc -> ids(child, acc, path ++ [:children, i])
        _, acc -> acc
      end)
    end
  end
end
