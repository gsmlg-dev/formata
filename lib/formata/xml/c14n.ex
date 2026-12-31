defmodule Formata.XML.C14N do
  @moduledoc """
  Canonical XML 1.0 and Exclusive XML Canonicalization 1.0 for Formata trees.

  Canonical output is UTF-8, without a BOM or XML declaration. Prefixes and
  character data are preserved. Attributes are sorted by namespace URI and
  local name, empty elements are expanded, and CDATA is written as text.

      iex> alias Formata.XML
      iex> XML.canonicalize("<r b='2' a='1'><!--note--><e/></r>")
      {:ok, ~s(<r a="1" b="2"><e></e></r>)}
      iex> {:ok, doc} = XML.decode(~s(<r xmlns:p="urn:p" xml:lang="en"><p:a/></r>))
      iex> XML.canonicalize(doc, select: "/*/*")
      {:ok, ~s(<p:a xmlns:p="urn:p" xml:lang="en"></p:a>)}
      iex> XML.canonicalize(doc, select: "/*/*", mode: :exclusive)
      {:ok, ~s(<p:a xmlns:p="urn:p"></p:a>)}

  ## Options

    * `:mode` — `:inclusive` (default) or `:exclusive`. Exclusive mode renders
      a binding where an element or attribute name needs it.
    * `:with_comments` — retain comments (default `false`). Processing
      instructions are always retained within the selected tree.
    * `:inclusive_prefixes` — in exclusive mode, also retain the listed
      prefixes, e.g. `["#default", "xs"]`. Include prefixes that occur only
      in attribute values or text if their bindings matter.
    * `:select` — XPath string or compiled query selecting exactly one
      element. The entire subtree is rendered. Inclusive mode carries over
      in-scope namespaces and the nearest ancestor values of `xml:*` attributes.
      Exclusive mode omits inherited `xml:*` attributes.
    * `:xpath_options` — options for `Formata.XML.XPath.evaluate/3`, including
      query prefix bindings and resource limits. Requires `:select`.

  A bare element is a standalone root and must supply its own declarations.
  Pass the original document with `:select` to preserve ancestor context.
  For binary input, `dtd: :internal` enables internal entity expansion and
  attribute defaults before selection. Canonical bytes omit the DOCTYPE.
  Arbitrary XPath node-sets and Canonical XML 1.1 are outside this API.
  Relative namespace URIs are rejected.

  The limits of `Formata.XML` apply to canonical output, counting the
  selected element at depth zero. Omitted comments still count as nodes.
  The attribute limit includes declarations and any inherited attributes
  rendered on the same start tag. For binary input, the same limits apply
  independently to parsing the whole document before selection.
  """

  alias Formata.{Codec, Error}
  alias Formata.XML.{Document, Element, Encoder, Limits, Namespaces, Syntax, XPath}

  @keys [:mode, :with_comments, :inclusive_prefixes, :select, :xpath_options]

  @doc "Returns canonical UTF-8 bytes for a document, standalone element or XML binary."
  @spec canonicalize(term, keyword) :: {:ok, binary} | {:error, Formata.XML.errors()}
  def canonicalize(source, opts \\ []) do
    with {:ok, data} <- canonicalize_to_iodata(source, opts), do: {:ok, IO.iodata_to_binary(data)}
  end

  @doc "Returns the canonical bytes as iodata without flattening the result."
  @spec canonicalize_to_iodata(term, keyword) :: {:ok, iodata} | {:error, Formata.XML.errors()}
  def canonicalize_to_iodata(source, opts \\ []) do
    with {:ok, config, limits} <- options(opts),
         {:ok, tree} <- decode(source, limits),
         {:ok, root, ancestors} <- select(tree, config, limits) do
      Encoder.canonicalize(root, ancestors, limits, config)
    end
  end

  defp decode(binary, limits) when is_binary(binary),
    do: Formata.XML.Parser.decode(binary, limits)

  defp decode(tree, _), do: {:ok, tree}

  defp select(tree, %{select: query} = config, limits) do
    with {:ok, path} <- XPath.element_path(tree, query, Map.get(config, :xpath_options, [])),
         :ok <- check_bindings(tree, limits) do
      {root, ancestors} = List.pop_at(path, -1)
      {:ok, root, ancestors}
    end
  end

  defp select(tree, _, _), do: {:ok, tree, []}

  # C14N 1.0 §2.1 rejects relative bindings anywhere in the source, even
  # outside a selected subtree. Walk only after XPath has bounded the tree.
  defp check_bindings(%Document{root: root}, limits), do: check_bindings(root, limits)

  defp check_bindings(%Element{namespaces: ns, children: children}, limits)
       when is_map(ns) and not is_struct(ns) do
    cond do
      map_size(ns) > limits.max_attributes ->
        Error.error(:encode, :limit_exceeded, "XML max_attributes exceeded",
          backend: __MODULE__,
          format: :xml,
          details: %{limit: :max_attributes, max: limits.max_attributes, actual: map_size(ns)}
        )

      Enum.all?(ns, fn {_, uri} -> Namespaces.absolute_or_empty?(uri) end) ->
        Enum.reduce_while(children, :ok, fn
          %Element{} = child, _ ->
            case check_bindings(child, limits) do
              :ok -> {:cont, :ok}
              error -> {:halt, error}
            end

          _, _ ->
            {:cont, :ok}
        end)

      true ->
        invalid_namespace()
    end
  end

  defp check_bindings(_, _), do: invalid_namespace()

  defp invalid_namespace do
    Error.error(:encode, :invalid_namespace, "canonical XML requires absolute namespace URIs",
      backend: __MODULE__,
      format: :xml
    )
  end

  defp options(opts) do
    if Keyword.keyword?(opts) and length(opts) == map_size(Map.new(opts)) do
      {custom, common} = Keyword.split(opts, @keys)

      specs = [
        {:mode, &(&1 in [:inclusive, :exclusive]), ":inclusive or :exclusive"},
        {:with_comments, &is_boolean/1, "a boolean"},
        {:inclusive_prefixes, &prefixes?/1, "a list of namespace prefixes or #default"},
        {:select, &(is_binary(&1) or is_struct(&1, XPath)), "an XPath string or compiled query"},
        {:xpath_options, &Keyword.keyword?/1, "XPath options"}
      ]

      with :ok <- Codec.check_options(custom, specs, backend: __MODULE__, format: :xml),
           {:ok, limits} <- Limits.parse(common) do
        config = Map.merge(%{mode: :inclusive, with_comments: false}, Map.new(custom))

        cond do
          config.mode != :exclusive and Map.has_key?(config, :inclusive_prefixes) ->
            invalid(":inclusive_prefixes requires :exclusive mode")

          Map.has_key?(config, :xpath_options) and not Map.has_key?(config, :select) ->
            invalid(":xpath_options requires :select")

          true ->
            prefixes = MapSet.new(Map.get(config, :inclusive_prefixes, []), &prefix/1)
            {:ok, Map.put(config, :inclusive_prefixes, prefixes), limits}
        end
      end
    else
      invalid("expected unique canonicalization keyword options")
    end
  end

  defp prefix("#default"), do: nil
  defp prefix(name), do: name

  defp prefixes?([]), do: true
  defp prefixes?(["#default" | tail]), do: prefixes?(tail)

  defp prefixes?([name | tail]) when is_binary(name) and name != "xmlns",
    do: Syntax.valid_ncname?(name) and prefixes?(tail)

  defp prefixes?(_), do: false

  defp invalid(message) do
    Error.error(:unsupported, :invalid_option, message, backend: __MODULE__, format: :xml)
  end

  # The first included element may have ancestors outside the output tree.
  # All subsequent changes originate in the element's own declarations.
  @doc false
  def declarations(config, element, scope, rendered, depth) do
    local = if depth == 0, do: scope, else: element.namespaces

    prefixes =
      case config.mode do
        :inclusive ->
          Map.keys(local)

        :exclusive ->
          used = for %{name: %{prefix: p}} <- element.attributes, p != nil, do: p
          listed = for {p, _} <- local, MapSet.member?(config.inclusive_prefixes, p), do: p
          [element.name.prefix | used ++ listed]
      end

    # A missing default represents xmlns="". Track output bindings separately
    # so an invisible rebind or reset takes effect at its first visible use.
    changes =
      for prefix <- Enum.uniq(prefixes),
          prefix != "xml",
          scope[prefix] != rendered[prefix],
          do: {prefix, scope[prefix] || ""}

    next =
      Enum.reduce(changes, rendered, fn
        {nil, ""}, acc -> Map.delete(acc, nil)
        {prefix, uri}, acc -> Map.put(acc, prefix, uri)
      end)

    {Enum.sort(changes), next}
  end
end
