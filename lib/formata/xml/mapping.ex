defmodule Formata.XML.Mapping do
  @moduledoc """
  A reversible projection of expanded XML content into JSON values.
  Like XML serialization, this omits the optional DTD metadata. Decoding
  the projection returns a document with `doctype: nil`.

  The four document keys are `declaration`, `prolog`, `root`, and `epilog`.
  A declaration is null or an object with `version`, `encoding`, and
  `standalone`. The prolog and epilog are arrays of comments and processing
  instructions. An element contains its qualified name, an ordered list of
  attribute pairs, and an ordered list of children. On import, namespace
  declarations can occur anywhere in the attribute list and apply to the
  entire element. On export they come first, with the default declaration
  followed by prefixes in lexical order. Ordinary attributes retain their
  relative order.

  Text is a string. The other child nodes are objects with the key `element`,
  `comment`, `cdata`, or `pi` (the latter also has `data`). XML names only occur as
  values, so an element named "comment" cannot collide with a comment node.
  All fields are required. Unknown fields and duplicate expanded attributes
  produce structured transformation errors.

      iex> {:ok, doc} = Formata.XML.decode("<p id='7'>Hi<b/>!</p>")
      iex> {:ok, map} = Formata.XML.Mapping.to_map(doc)
      iex> map["root"]
      %{"element" => "p", "attributes" => [["id", "7"]],
        "children" => ["Hi", %{"element" => "b", "attributes" => [], "children" => []}, "!"]}
      iex> Formata.XML.Mapping.from_map(map) == {:ok, doc}
      true

  Both operations accept the limits of `Formata.XML`. The byte budget applies
  to the serialized XML, independently of the JSON representation.
  """

  alias Formata.Error
  alias Formata.XML.{CDATA, Comment, Declaration, Document, Element, Encoder, Limits}
  alias Formata.XML.{Name, Namespaces, ProcessingInstruction}

  @type errors :: [Error.t(), ...]

  @doc "Projects a valid XML document into an ordered, string-keyed representation."
  @spec to_map(term, keyword) :: {:ok, map} | {:error, errors}
  def to_map(document, opts \\ [])

  def to_map(%Document{} = document, opts) do
    with {:ok, limits} <- Limits.parse(opts),
         {:ok, _} <- Encoder.encode_to_iodata(document, limits) do
      {:ok,
       %{
         "declaration" => export_declaration(document.declaration),
         "prolog" => Enum.map(document.prolog, &export/1),
         "root" => export(document.root),
         "epilog" => Enum.map(document.epilog, &export/1)
       }}
    else
      error -> transform_error(error)
    end
  end

  def to_map(_, _), do: invalid_document()

  defp export_declaration(nil), do: nil

  defp export_declaration(d),
    do: %{"version" => d.version, "encoding" => d.encoding, "standalone" => d.standalone}

  defp export(%Element{} = element) do
    declarations =
      Enum.map(Enum.sort(element.namespaces), fn
        {nil, uri} -> ["xmlns", uri]
        {prefix, uri} -> ["xmlns:" <> prefix, uri]
      end)

    %{
      "element" => lexical(element.name),
      "attributes" => declarations ++ Enum.map(element.attributes, &[lexical(&1.name), &1.value]),
      "children" => Enum.map(element.children, &export/1)
    }
  end

  defp export(%CDATA{value: value}), do: %{"cdata" => value}
  defp export(%Comment{value: value}), do: %{"comment" => value}

  defp export(%ProcessingInstruction{target: target, data: data}),
    do: %{"pi" => target, "data" => data}

  defp export(text) when is_binary(text), do: text

  defp lexical(%Name{prefix: nil, local: local}), do: local
  defp lexical(%Name{prefix: prefix, local: local}), do: prefix <> ":" <> local

  @doc "Reconstructs a document from the exact projection produced by to_map/2."
  @spec from_map(term, keyword) :: {:ok, Document.t()} | {:error, errors}
  def from_map(data, opts \\ [])

  def from_map(
        %{"declaration" => decl, "prolog" => before, "root" => root, "epilog" => after_root} =
          map,
        opts
      )
      when map_size(map) == 4 do
    with {:ok, limits} <- Limits.parse(opts) do
      state = %{limits: limits, bytes: 0, nodes: 0}
      declaration = declaration(decl)
      {prolog, state} = sequence(before, nil, 0, ["prolog"], state)
      {element, state} = element(root, Namespaces.initial(), 0, ["root"], state)
      {epilog, _} = sequence(after_root, nil, 0, ["epilog"], state)

      doc = %Document{declaration: declaration, prolog: prolog, root: element, epilog: epilog}

      case Encoder.encode_to_iodata(doc, limits) do
        {:ok, _} ->
          {:ok, doc}

        {:error, errors} ->
          transform_error({:error, Enum.map(errors, &%{&1 | path: input_path(&1.path, root)})})
      end
    else
      error -> transform_error(error)
    end
  catch
    {__MODULE__, error} -> {:error, [error]}
  end

  def from_map(_, _), do: invalid_document()

  defp declaration(nil), do: nil

  defp declaration(%{"version" => "1.0", "encoding" => enc, "standalone" => flag} = map)
       when map_size(map) == 3 and enc in [nil, "UTF-8"] and flag in [nil, false, true],
       do: %Declaration{encoding: enc, standalone: flag}

  defp declaration(_), do: invalid(["declaration"])

  defp element(
         %{"element" => name, "attributes" => pairs, "children" => children} = map,
         scope,
         depth,
         path,
         state
       )
       when map_size(map) == 3 and is_binary(name) do
    limit(state, :max_depth, depth, path)
    state = charge_node(state, byte_size(name) + 3, path)
    {attrs, state} = attributes(pairs, 0, [], ["attributes" | path], state)

    case Namespaces.resolve(name, attrs, scope) do
      {:ok, expanded, attributes, declarations, next} ->
        {children, state} = sequence(children, next, depth + 1, ["children" | path], state)

        {%Element{
           name: expanded,
           attributes: attributes,
           namespaces: declarations,
           children: children
         }, state}

      {:error, code, message} ->
        # The resolver reports errors for the whole start tag. Check the
        # attributes with a known-good element name to locate the failure.
        field =
          case Namespaces.resolve("root", attrs, scope) do
            {:ok, _, _, _, _} -> "element"
            {:error, _, _} -> "attributes"
          end

        fail([field | path], code, message)
    end
  end

  defp element(_, _, _, path, _), do: invalid(path)

  defp attributes([], _, acc, _, state), do: {Enum.reverse(acc), state}

  defp attributes([[key, value] | rest], count, acc, path, state)
       when is_binary(key) and is_binary(value) do
    limit(state, :max_attributes, count + 1, [count | path])
    state = charge_bytes(state, byte_size(key) + byte_size(value) + 4, [count | path])
    attributes(rest, count + 1, [{key, value} | acc], path, state)
  end

  defp attributes(_, count, _, path, _), do: invalid([count | path])

  defp sequence(nodes, scope, depth, path, state, index \\ 0, acc \\ [])
  defp sequence([], _, _, _, state, _, acc), do: {Enum.reverse(acc), state}

  defp sequence([item | rest], scope, depth, path, state, index, acc) do
    {child, state} = node(item, scope, depth, [index | path], state)
    sequence(rest, scope, depth, path, state, index + 1, [child | acc])
  end

  defp sequence(_, _, _, path, _, _, _), do: invalid(path)

  defp node(%{"comment" => value} = map, _, _, path, state)
       when map_size(map) == 1 and is_binary(value),
       do: {%Comment{value: value}, charge_node(state, byte_size(value) + 7, path)}

  defp node(%{"pi" => target, "data" => data} = map, _, _, path, state)
       when map_size(map) == 2 and is_binary(target) and is_binary(data),
       do:
         {%ProcessingInstruction{target: target, data: data},
          charge_node(state, byte_size(target) + byte_size(data) + 4, path)}

  # A nil scope permits only comments and processing instructions outside the root.
  defp node(_, nil, _, path, _), do: invalid(path)

  defp node(%{"cdata" => value} = map, _, _, path, state)
       when map_size(map) == 1 and is_binary(value),
       do: {%CDATA{value: value}, charge_node(state, byte_size(value) + 12, path)}

  defp node(text, _, _, path, state) when is_binary(text),
    do: {text, charge_node(state, byte_size(text), path)}

  defp node(item, scope, depth, path, state), do: element(item, scope, depth, path, state)

  # Charge a lower bound before expanding names or descending into subtrees.
  # The encoder then validates the exact escaped size and all raw delimiters.
  defp charge_node(state, bytes, path) do
    limit(state, :max_nodes, state.nodes + 1, path)
    charge_bytes(%{state | nodes: state.nodes + 1}, bytes, path)
  end

  defp charge_bytes(state, bytes, path) do
    total = state.bytes + bytes
    limit(state, :max_bytes, total, path)
    %{state | bytes: total}
  end

  defp limit(state, key, actual, path) do
    max = Map.fetch!(state.limits, key)

    if actual > max,
      do:
        fail(path, :limit_exceeded, "XML #{key} exceeded", %{limit: key, max: max, actual: actual})
  end

  defp invalid_document do
    Error.error(
      :transform,
      :invalid_mapping,
      "expected an XML document or its ordered projection",
      backend: __MODULE__,
      format: :xml
    )
  end

  defp invalid(path), do: fail(path, :invalid_mapping, "invalid node or field in XML projection")

  defp fail(path, code, message, details \\ %{}) do
    error =
      Error.new(:transform, code, message,
        backend: __MODULE__,
        format: :xml,
        path: Enum.reverse(path),
        details: details
      )

    throw({__MODULE__, error})
  end

  defp transform_error({:error, errors}) do
    {:error, Enum.map(errors, &%{&1 | kind: :transform, format: :xml, backend: __MODULE__})}
  end

  # Encoder paths are relative to the AST root. Translate back through the
  # original map only on failure, as the AST separates namespace declarations
  # from ordinary attributes and their indices can differ.
  defp input_path([key | rest], _) when key in [:prolog, :epilog, :declaration],
    do: [Atom.to_string(key) | rest]

  defp input_path(path, root), do: ["root" | node_path(path, root)]

  defp node_path([:children, index | rest], node),
    do: ["children", index | node_path(rest, Enum.at(node["children"], index))]

  defp node_path([:attributes, index], node) do
    {_, source_index} =
      node["attributes"]
      |> Stream.with_index()
      |> Stream.reject(fn {[key, _], _} -> declaration_name?(key) end)
      |> Enum.at(index)

    ["attributes", source_index]
  end

  defp node_path([:namespaces], _), do: ["attributes"]
  defp node_path([:name], _), do: ["element"]
  defp node_path([], _), do: []

  defp declaration_name?("xmlns"), do: true
  defp declaration_name?("xmlns:" <> _), do: true
  defp declaration_name?(_), do: false
end
