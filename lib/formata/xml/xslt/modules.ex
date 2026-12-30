defmodule Formata.XML.XSLT.Modules do
  @moduledoc false
  import Formata.XML.XSLT, only: [fail: 2, fail: 3]

  # Assign one rank per import in postorder. Includes contribute declarations
  # to the current rank. Each rank's subtree is a contiguous interval, which
  # lets apply-imports exclude unrelated siblings in the import tree.
  def expand(root, opts, read) do
    state = %{
      read: read,
      opts: opts,
      remaining: opts.max_documents - 1,
      rank: 0,
      groups: [],
      bytes: opts.bytes
    }

    base = if opts.base_uri, do: resolve(nil, opts.base_uri)
    state = group(root, base, [base], state)
    Enum.reverse(state.groups)
  end

  defp group(sheet, base, path, state) do
    start = state.rank
    {nodes, state} = expand_sheet(sheet, base, path, state)
    rank = state.rank
    group = {rank, start, nodes}
    %{state | rank: rank + 1, groups: [group | state.groups]}
  end

  defp expand_sheet(nodes, base, path, state) do
    {parts, {_, state}} =
      Enum.map_reduce(nodes, {true, state}, fn
        %{tag: "import"}, {false, _} ->
          fail(:invalid_stylesheet, "imports must precede other declarations")

        %{tag: tag} = n, {_, state} when tag in ["include", "import"] ->
          kind = if tag == "include", do: :include, else: :import
          {top, uri, state} = fetch(n, kind, base, path, state)

          case kind do
            :include ->
              {included, state} = expand_sheet(top, uri, [uri | path], state)
              {included, {false, state}}

            :import ->
              {[], {true, group(top, uri, [uri | path], state)}}
          end

        node, {_, state} ->
          {[node], {false, state}}
      end)

    {List.flatten(parts), state}
  end

  defp fetch(node, kind, base, path, state) do
    href = node.attrs["href"]

    unless node.children == [] and (node.forward or map_size(node.attrs) == 1) and is_binary(href) and
             href != "",
           do: fail(:invalid_stylesheet, "expected an empty stylesheet directive with href")

    uri = resolve(base, href)
    if uri in path, do: fail(:module_cycle, "circular stylesheet reference", %{uri: uri})

    if state.remaining <= 0,
      do: fail(:limit_exceeded, "stylesheet document limit exceeded", %{limit: :max_documents})

    req = %{kind: kind, location: href, base_uri: base, uri: uri}

    resolver =
      state.opts.resolver ||
        fail(:resolution_failed, "stylesheet requires an explicit resolver", req)

    input =
      case request(resolver, req) do
        {:ok, input} ->
          input

        {:error, reason} ->
          fail(:resolution_failed, "stylesheet resolution failed", Map.put(req, :reason, reason))

        _ ->
          fail(:invalid_resolver, "invalid stylesheet resolver reply", req)
      end

    {top, size} = state.read.(input, state.bytes)
    {top, uri, %{state | remaining: state.remaining - 1, bytes: state.bytes - size}}
  end

  # As in the schema resolver, convert application failures to diagnostics.
  # Keep exception messages and thrown values out of error details.
  defp request(resolver, req) do
    resolver.(req)
  rescue
    error -> {:error, error.__struct__}
  catch
    :throw, _ -> {:error, :throw}
  end

  # Resolve identifiers only. A relative catalog path has no implicit
  # working directory. Preserve leading .. segments for the caller.
  defp resolve(base, ref) do
    with true <- byte_size(ref) <= 8192,
         encoded <- URI.encode(ref, &(&1 in 33..126)),
         false <- Regex.match?(~r/%(?![a-fA-F0-9]{2})/, encoded),
         %{} = parts <- :uri_string.parse(encoded),
         false <- Map.has_key?(parts, :fragment),
         uri when is_binary(uri) and byte_size(uri) <= 8192 <- merge(base, encoded, parts) do
      uri
    else
      _ -> fail(:invalid_location, "invalid stylesheet URI or unsupported fragment")
    end
  end

  defp merge(base, ref, parts) do
    parent = :uri_string.parse(base || "")

    cond do
      Map.has_key?(parts, :scheme) ->
        :uri_string.resolve(ref, "file:///")

      Map.has_key?(parent, :scheme) ->
        :uri_string.resolve(ref, base)

      Map.has_key?(parts, :host) or Map.has_key?(parent, :host) or
        String.starts_with?(parts.path, "/") or String.starts_with?(parent.path, "/") ->
        case :uri_string.resolve(ref, "file:" <> (base || "/")) do
          "file:" <> uri -> uri
          other -> other
        end

      parts.path == "" ->
        :uri_string.recompose(Map.merge(parent, Map.delete(parts, :path)))

      true ->
        segments = Enum.drop(String.split(parent.path, "/"), -1) ++ String.split(parts.path, "/")
        segments = if List.last(segments) in [".", ".."], do: segments ++ [""], else: segments

        reversed =
          Enum.reduce(segments, [], fn
            ".", acc -> acc
            "..", [h | t] when h != ".." -> t
            part, acc -> [part | acc]
          end)

        :uri_string.recompose(%{parts | path: Enum.join(Enum.reverse(reversed), "/")})
    end
  end
end
