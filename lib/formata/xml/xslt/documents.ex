defmodule Formata.XML.XSLT.Documents do
  @moduledoc false

  alias Formata.XML
  alias Formata.XML.{Attribute, Document, Element, Resource, Syntax, XSLT}
  alias Formata.XML.XPath.{Budget, Evaluator, Index, Values}
  alias Formata.XML.XSLT.{Compiler, Result}
  import Formata.XML.XSLT, only: [fail: 2, fail: 3]

  @xml "http://www.w3.org/XML/1998/namespace"
  @xml_base {@xml, "base"}

  # The same URI must always identify the same document within a run.
  def check_source(doc, modules, uri) when is_binary(uri) and is_map_key(modules, uri) do
    if Map.fetch!(modules, uri) != doc do
      fail(:invalid_option, "source_uri identifies a different stylesheet document", %{uri: uri})
    end

    :ok
  end

  def check_source(_, _, _), do: :ok

  # The common single-document case keeps the ordinary XPath tuple.
  # Every document-capable invocation gets its own cache and counters.
  def init(index, %{program: %{documents: docs}} = state) when map_size(docs) > 0 do
    uri = state.limits.source_uri

    Map.merge(state, %{
      index: Index.forest(index, state.ids),
      roots: if(uri, do: %{uri => 0}, else: %{}),
      uris: %{0 => uri},
      index_nodes: tuple_size(index),
      external_documents: 0,
      external_bytes: 0
    })
  end

  def init(_, state), do: state

  # XSLT 1.0 section 12.1. A node-set supplies one URI and, by default,
  # one base per node. An explicit second argument supplies a shared base.
  def load(origin, [arg | rest], ctx, state) do
    {value, state} = Evaluator.eval(arg, ctx, state)

    {base, state} =
      case rest do
        [] when is_list(value) ->
          {:per_node, state}

        [] ->
          {origin, state}

        [expr] ->
          case Evaluator.eval(expr, ctx, state) do
            {[], state} -> {:empty, state}
            {[first | _], state} -> node_base(first, state)
            _ -> fail(:invalid_type, "document() requires a node-set as its second argument")
          end
      end

    if is_list(value) do
      {set, state} =
        Enum.reduce(value, {MapSet.new(), state}, fn id, {set, state} ->
          {ref, state} = Index.string(state.index, id, state)
          {origin, state} = if base == :per_node, do: node_base(id, state), else: {base, state}
          {found, state} = lookup(ref, origin, state)
          {Enum.into(found, set), state}
        end)

      {Enum.sort(set), Budget.charge(state, MapSet.size(set))}
    else
      lookup(Values.string(value), base, state)
    end
  end

  # The document root has its own base, distinct from xml:base on the
  # document element. Attribute and namespace nodes inherit their owner's.
  defp node_base(id, state) do
    root = Index.root(id)
    uri = Map.fetch!(state.uris, root)
    # XML Base §4.3 resolves the URI in xml:base against the parent's
    # base, so document(@xml:base) must not apply it twice.
    start =
      case Index.node_at(state.index, id) do
        %Attribute{name: %{uri: @xml, local: "base"}} ->
          Index.parent(state.index, Index.parent(state.index, id))

        _ ->
          id
      end

    {refs, state} = bases(start, root, [], state)
    base = Enum.reduce(refs, uri, fn ref, base -> Resource.resolve(base, ref) end)
    owner = if base == uri, do: root, else: base
    {{owner, base}, state}
  end

  defp bases(root, root, acc, state), do: {acc, state}

  defp bases(id, root, acc, state) do
    {acc, state} =
      case Index.node_at(state.index, id) do
        %Element{} = el ->
          state = Budget.charge(state, 1 + length(el.attributes))

          case XML.attribute(el, @xml_base) do
            value when value in [nil, ""] -> {acc, state}
            ref -> {[ref | acc], Budget.string(state, ref)}
          end

        _ ->
          {acc, Budget.charge(state)}
      end

    bases(Index.parent(state.index, id), root, acc, state)
  end

  defp lookup(ref, base, state) do
    if byte_size(ref) > 8192, do: fail(:invalid_location, "document URI exceeds 8192 bytes")
    state = Budget.string(state, ref)

    {location, fragment} =
      case :binary.split(ref, "#") do
        [location] ->
          {location, nil}

        [location, ""] ->
          {location, nil}

        [location, encoded] ->
          name = URI.decode(encoded)

          unless Syntax.valid_ncname?(name),
            do: fail(:invalid_location, "expected an xml:id fragment")

          {location, name}
      end

    case resolve(location, base, state) do
      {nil, state} ->
        {[], state}

      {root, state} when is_nil(fragment) ->
        {[root], state}

      {root, state} ->
        case Map.fetch(Index.ids(state.index, root), fragment) do
          :error -> {[], state}
          {:ok, id} -> {[id], state}
        end
    end
  end

  # Erratum E14 permits an empty result for a relative URI without a
  # base node. An absolute URI does not need a base.
  defp resolve(ref, :empty, state) do
    if Regex.match?(~r/\A[A-Za-z][A-Za-z0-9+.\-]*:/, ref),
      do: resolve(ref, {nil, nil}, state),
      else: {nil, state}
  end

  defp resolve("", {root, _}, state) when is_integer(root), do: {root, state}

  defp resolve(location, {owner, base}, state) do
    uri = if location == "", do: owner, else: Resource.resolve(base, location)

    case Map.fetch(state.roots, uri) do
      {:ok, root} ->
        {root, state}

      :error ->
        # Even an empty element requires a document and an element slot.
        Result.limit(state, :max_index_nodes, state.index_nodes + 2)

        {doc, state} =
          case Map.fetch(state.program.documents, uri) do
            {:ok, doc} ->
              {doc, state}

            :error ->
              fetch(%{kind: :document, location: location, base_uri: base, uri: uri}, state)
          end

        index(doc, uri, state)
    end
  end

  defp fetch(req, state) do
    resolver =
      state.limits.document_resolver ||
        fail(:resolution_failed, "document() requires an explicit document resolver", req)

    count = state.external_documents + 1
    Result.limit(state, :max_external_documents, count)
    Result.limit(state, :max_external_bytes, state.external_bytes + 1)

    case Resource.request(resolver, req) do
      {:ok, input}
      when is_binary(input) or is_struct(input, Document) or is_struct(input, Element) ->
        {doc, size} = read(input, state)
        {doc, %{state | external_documents: count, external_bytes: state.external_bytes + size}}

      {:error, reason} ->
        fail(:resolution_failed, "XML document resolution failed", Map.put(req, :reason, reason))

      _ ->
        fail(:invalid_resolver, "invalid document resolver reply", req)
    end
  end

  defp read(input, state) do
    remaining = state.limits.max_external_bytes - state.external_bytes
    limit = min(remaining, state.limits.max_bytes)
    XSLT.read_document(input, %{state.limits | max_bytes: limit})
  catch
    {:xslt, %{details: %{limit: :max_bytes, actual: actual}} = error} ->
      Result.limit(state, :max_external_bytes, state.external_bytes + actual)
      throw({:xslt, error})
  end

  defp index(doc, uri, state) do
    remaining = state.max_nodes - state.index_nodes
    doc = strip(doc, state.program.whitespace)
    {tuple, 0, updated} = Index.build(doc, %{state | ids: %{}, max_nodes: remaining})
    {forest, root} = Index.append(state.index, tuple, updated.ids)

    {root,
     %{
       state
       | used: updated.used,
         index: forest,
         roots: Map.put(state.roots, uri, root),
         uris: Map.put(state.uris, root, uri),
         index_nodes: state.index_nodes + tuple_size(tuple)
     }}
  catch
    {:xpath_error, :limit_exceeded, _, %{limit: :max_nodes, actual: n}} ->
      Result.limit(state, :max_index_nodes, state.index_nodes + n)
  end

  def strip(doc, []), do: doc

  def strip(doc, rules) do
    rules = Map.new(Enum.reverse(rules))
    %{doc | root: strip_element(doc.root, rules, false)}
  end

  defp strip_element(el, rules, preserve) do
    preserve =
      case Formata.XML.attribute(el, {"http://www.w3.org/XML/1998/namespace", "space"}) do
        "preserve" -> true
        "default" -> false
        _ -> preserve
      end

    uri = el.name.uri

    {_, strip?} =
      Enum.map([{uri, el.name.local}, {uri, :any}, :any], &Map.get(rules, &1, {-1, false}))
      |> Enum.max_by(&elem(&1, 0))

    strip = not preserve and strip?

    children =
      Enum.flat_map(Compiler.coalesce(el.children), fn
        %Element{} = child -> [strip_element(child, rules, preserve)]
        text when is_binary(text) -> if strip and Compiler.whitespace?(text), do: [], else: [text]
        node -> [node]
      end)

    %{el | children: children}
  end
end
