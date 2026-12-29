defmodule Formata.XML.Encoder do
  @moduledoc false

  alias Formata.Error
  alias Formata.XML.{Attribute, CDATA, Comment, Declaration, Document, Element, Name}
  alias Formata.XML.{Namespaces, ProcessingInstruction, Syntax}

  @spec encode_to_iodata(term, map) :: {:ok, iodata} | {:error, [Error.t(), ...]}
  def encode_to_iodata(input, limits) do
    state = %{limits: limits, bytes: 0, nodes: 0, output: []}
    result = document(input, state)
    {:ok, Enum.reverse(result.output)}
  catch
    {__MODULE__, error} -> {:error, [error]}
  end

  defp document(
         %Document{
           declaration: decl,
           prolog: before,
           root: %Element{} = root,
           epilog: after_root
         },
         state
       ) do
    state
    |> declaration(decl)
    |> sequence(before, nil, 0, [:prolog])
    |> element(root, Namespaces.initial(), 0, [])
    |> sequence(after_root, nil, 0, [:epilog])
  end

  defp document(%Element{} = root, state), do: element(state, root, Namespaces.initial(), 0, [])
  defp document(_, _), do: fail([], :invalid_root, "expected an XML document or root element")

  defp declaration(state, nil), do: state

  defp declaration(state, %Declaration{version: "1.0", encoding: encoding, standalone: standalone})
       when encoding in [nil, "UTF-8"] and standalone in [nil, true, false] do
    enc = if encoding, do: ~s( encoding="UTF-8"), else: ""

    flag =
      case standalone do
        nil -> ""
        true -> ~s( standalone="yes")
        false -> ~s( standalone="no")
      end

    put(state, [~s(<?xml version="1.0"), enc, flag, "?>"], [:declaration])
  end

  defp declaration(_, _), do: invalid([:declaration], "invalid XML 1.0 UTF-8 declaration")

  defp element(
         state,
         %Element{name: name, attributes: attrs, namespaces: ns, children: children},
         scope,
         depth,
         path
       )
       when is_map(ns) and not is_struct(ns) and is_list(attrs) and is_list(children) do
    limit(state, :max_depth, depth, path)
    limit(state, :max_attributes, map_size(ns), path)
    state = count_node(state, path)
    tag = qname(name, state, [:name | path])
    state = put(state, ["<", tag], path)

    {declarations, state} =
      Enum.map_reduce(Enum.sort(ns), state, fn {prefix, uri}, acc ->
        key = namespace_key(prefix, acc, [:namespaces | path])
        {{key, uri}, attribute(acc, key, uri, [:namespaces | path])}
      end)

    {pairs, state} = attributes(attrs, 0, map_size(ns), [], state, path)

    # Resolve against this element's declarations just as the reader does. Reject
    # ASTs that would silently change expanded names when read back.
    child_scope =
      case Namespaces.resolve(tag, declarations ++ pairs, scope) do
        {:ok, ^name, ^attrs, ^ns, next} -> next
        {:ok, _, _, _, _} -> invalid(path, "XML names disagree with their namespace bindings")
        {:error, code, message} -> fail(path, code, message)
      end

    case children do
      [] ->
        put(state, "/>", path)

      _ ->
        state
        |> put(">", path)
        |> sequence(children, child_scope, depth + 1, [:children | path])
        |> put(["</", tag, ">"], path)
    end
  end

  defp element(_, _, _, _, path), do: invalid(path, "invalid XML element")

  defp attributes([], _, _, pairs, state, _), do: {Enum.reverse(pairs), state}

  defp attributes([%Attribute{name: name, value: value} | tail], index, base, pairs, state, path) do
    attr_path = [index, :attributes | path]
    limit(state, :max_attributes, base + index + 1, attr_path)
    key = qname(name, state, attr_path)
    state = attribute(state, key, value, attr_path)
    attributes(tail, index + 1, base, [{key, value} | pairs], state, path)
  end

  defp attributes(_, index, _, _, _, path),
    do: invalid([index, :attributes | path], "invalid XML attribute")

  defp qname(%Name{local: local, prefix: nil}, state, path), do: ncname(local, state, path)

  defp qname(%Name{local: local, prefix: prefix}, state, path) do
    ncname(prefix, state, path) <> ":" <> ncname(local, state, path)
  end

  defp qname(_, _, path), do: invalid(path, "expected an XML name")

  defp namespace_key(nil, _, _), do: "xmlns"
  defp namespace_key(prefix, state, path), do: "xmlns:" <> ncname(prefix, state, path)

  defp ncname(name, state, path) when is_binary(name) do
    limit(state, :max_bytes, state.bytes + byte_size(name), path)
    if not Syntax.valid_ncname?(name), do: invalid(path, "invalid XML local name or prefix")
    name
  end

  defp ncname(_, _, path), do: invalid(path, "expected a binary XML name")

  defp attribute(state, key, value, path) do
    state
    |> put([" ", key, "=\""], path)
    |> escaped(value, :attribute, path)
    |> put("\"", path)
  end

  # A nil scope denotes document-level miscellaneous content.
  defp sequence(state, nodes, scope, depth, path, index \\ 0)
  defp sequence(state, [], _, _, _, _), do: state

  # Neither an empty text node nor a boundary between consecutive strings
  # can be recovered from serialized XML.
  defp sequence(_, ["" | _], _, _, path, index),
    do: invalid([index | path], "empty text nodes cannot be serialized")

  defp sequence(_, [a, b | _], _, _, path, index) when is_binary(a) and is_binary(b),
    do: invalid([index + 1 | path], "combine adjacent XML text nodes before encoding")

  defp sequence(state, [item | rest], scope, depth, path, index) do
    state = child(state, item, scope, depth, [index | path])
    sequence(state, rest, scope, depth, path, index + 1)
  end

  defp sequence(_, _, _, _, path, _), do: invalid(path, "expected a list of XML nodes")

  defp child(state, %Comment{value: value}, _, _, path) do
    state = count_node(state, path)
    raw(value, ["--", "\r"], state, path)
    if String.ends_with?(value, "-"), do: invalid(path, "XML comments cannot end with a hyphen")
    put(state, ["<!--", value, "-->"], path)
  end

  defp child(state, %ProcessingInstruction{target: target, data: data}, _, _, path) do
    state = count_node(state, path)
    ncname(target, state, path)

    if String.downcase(target, :ascii) == "xml",
      do: invalid(path, "reserved XML processing instruction target")

    raw(data, ["?>", "\r"], state, path)

    if String.starts_with?(data, [" ", "\t", "\n"]) do
      invalid(path, "leading whitespace in processing instruction data would be lost")
    end

    put(state, ["<?", target, if(data == "", do: "", else: " "), data, "?>"], path)
  end

  defp child(_, _, nil, _, path),
    do: invalid(path, "only comments and processing instructions may surround the root")

  defp child(state, %Element{} = node, scope, depth, path),
    do: element(state, node, scope, depth, path)

  defp child(state, %CDATA{value: value}, _, _, path) do
    state = count_node(state, path)
    raw(value, ["]]>", "\r"], state, path)
    put(state, ["<![CDATA[", value, "]]>"], path)
  end

  defp child(state, value, _, _, path) when is_binary(value) do
    state |> count_node(path) |> escaped(value, :text, path)
  end

  defp child(_, _, _, _, path), do: invalid(path, "invalid XML child node")

  # Literal CR is normalized to LF before parsing. Raw sections cannot use a
  # character reference to preserve it without changing the node's contents.
  defp raw(value, forbidden, state, path) do
    check_text(value, state, path)
    if String.contains?(value, forbidden), do: invalid(path, "invalid XML raw content")
  end

  defp check_text(value, state, path) when is_binary(value) do
    limit(state, :max_bytes, state.bytes + byte_size(value), path)
    if not Syntax.valid_chars?(value), do: invalid(path, "invalid XML 1.0 character or UTF-8")
  end

  defp check_text(_, _, path), do: invalid(path, "expected XML text as a UTF-8 binary")

  defp escaped(state, value, mode, path) do
    check_text(value, state, path)

    pattern =
      if mode == :text, do: ["&", "<", ">", "\r"], else: ["&", "<", ">", "\r", "\n", "\t", "\""]

    case :binary.match(value, pattern) do
      :nomatch -> put(state, value, path)
      _ -> escape_chunks(state, value, :binary.compile_pattern(pattern), path)
    end
  end

  # Bound temporary allocations on escape-heavy inputs. All patterns are
  # single ASCII bytes so UTF-8 characters can safely span two chunks.
  defp escape_chunks(state, <<chunk::binary-size(8192), rest::binary>>, pattern, path) do
    state
    |> put(:binary.replace(chunk, pattern, &escape/1, [:global]), path)
    |> escape_chunks(rest, pattern, path)
  end

  defp escape_chunks(state, chunk, pattern, path) do
    put(state, :binary.replace(chunk, pattern, &escape/1, [:global]), path)
  end

  defp escape("&"), do: "&amp;"
  defp escape("<"), do: "&lt;"
  defp escape(">"), do: "&gt;"
  defp escape("\""), do: "&quot;"
  defp escape("\r"), do: "&#xD;"
  defp escape("\n"), do: "&#xA;"
  defp escape("\t"), do: "&#x9;"

  defp put(state, chunk, path) do
    size = state.bytes + IO.iodata_length(chunk)
    limit(state, :max_bytes, size, path)
    %{state | bytes: size, output: [chunk | state.output]}
  end

  defp count_node(state, path) do
    limit(state, :max_nodes, state.nodes + 1, path)
    %{state | nodes: state.nodes + 1}
  end

  defp limit(state, key, actual, path) do
    max = Map.fetch!(state.limits, key)

    if actual > max,
      do:
        fail(path, :limit_exceeded, "XML #{key} exceeded", %{limit: key, max: max, actual: actual})
  end

  defp invalid(path, message), do: fail(path, :unrepresentable, message)

  defp fail(path, code, message, details \\ %{}) do
    error =
      Error.new(:encode, code, message,
        backend: __MODULE__,
        format: :xml,
        path: Enum.reverse(path),
        details: details
      )

    throw({__MODULE__, error})
  end
end
