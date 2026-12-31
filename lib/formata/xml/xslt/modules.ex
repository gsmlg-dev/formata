defmodule Formata.XML.XSLT.Modules do
  @moduledoc false
  alias Formata.XML.Resource
  alias Formata.XML.XSLT.Stylesheet
  import Formata.XML.XSLT, only: [fail: 2, fail: 3]

  # Assign one rank per import in postorder. Includes contribute declarations
  # to the current rank. Each rank's subtree is a contiguous interval, which
  # lets apply-imports exclude unrelated siblings in the import tree.
  def expand(doc, opts, read) do
    base = if opts.base_uri, do: Resource.resolve(nil, opts.base_uri)

    state = %{
      read: read,
      opts: opts,
      remaining: opts.max_documents - 1,
      rank: 0,
      groups: [],
      documents: %{base => doc},
      bytes: opts.bytes
    }

    state = group(Stylesheet.module(doc.root, base, opts.compatibility), [base], state)
    {Enum.reverse(state.groups), base, state.documents}
  end

  defp group(sheet, path, state) do
    start = state.rank
    {nodes, state} = expand_sheet(sheet, path, state)
    rank = state.rank
    group = {rank, start, nodes}
    %{state | rank: rank + 1, groups: [group | state.groups]}
  end

  defp expand_sheet(nodes, path, state) do
    {parts, {_, state}} =
      Enum.map_reduce(nodes, {true, state}, fn
        %{tag: "import"}, {false, _} ->
          fail(:invalid_stylesheet, "imports must precede other declarations")

        %{tag: tag} = n, {_, state} when tag in ["include", "import"] ->
          kind = if tag == "include", do: :include, else: :import
          {top, uri, state} = fetch(n, kind, path, state)

          case kind do
            :include ->
              {included, state} = expand_sheet(top, [uri | path], state)
              {included, {false, state}}

            :import ->
              {[], {true, group(top, [uri | path], state)}}
          end

        node, {_, state} ->
          {[node], {false, state}}
      end)

    {List.flatten(parts), state}
  end

  defp fetch(%{origin: {_, base}} = node, kind, path, state) do
    href = node.attrs["href"]

    unless node.children == [] and (node.forward or map_size(node.attrs) == 1) and is_binary(href) and
             href != "",
           do: fail(:invalid_stylesheet, "expected an empty stylesheet directive with href")

    uri = Resource.resolve(base, href)
    if uri in path, do: fail(:module_cycle, "circular stylesheet reference", %{uri: uri})

    if state.remaining <= 0,
      do: fail(:limit_exceeded, "stylesheet document limit exceeded", %{limit: :max_documents})

    req = %{kind: kind, location: href, base_uri: base, uri: uri}

    resolver =
      state.opts.resolver ||
        fail(:resolution_failed, "stylesheet requires an explicit resolver", req)

    input =
      case Resource.request(resolver, req) do
        {:ok, input} ->
          input

        {:error, reason} ->
          fail(:resolution_failed, "stylesheet resolution failed", Map.put(req, :reason, reason))

        _ ->
          fail(:invalid_resolver, "invalid stylesheet resolver reply", req)
      end

    {doc, size} = state.read.(input, state.bytes)

    state = %{
      state
      | remaining: state.remaining - 1,
        bytes: state.bytes - size,
        documents: Map.put_new(state.documents, uri, doc)
    }

    {Stylesheet.module(doc.root, uri, state.opts.compatibility), uri, state}
  end
end
