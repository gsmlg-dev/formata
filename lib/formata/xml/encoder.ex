defmodule Formata.XML.Encoder do
  @moduledoc false

  alias Formata.Error
  alias Formata.XML.{Attribute, CDATA, Comment, Declaration, Document, Element, Name}
  alias Formata.XML.{C14N, Namespaces, ProcessingInstruction, Syntax}

  @spec encode_to_iodata(term, map) :: {:ok, iodata} | {:error, [Error.t(), ...]}
  def encode_to_iodata(input, limits) do
    write(input, [], limits, nil)
  end

  @spec canonicalize(term, [Element.t()], map, map) :: {:ok, iodata} | {:error, [Error.t(), ...]}
  def canonicalize(input, ancestors, limits, config) do
    case write(input, ancestors, limits, config) do
      {:error, [error]} -> {:error, [%{error | backend: C14N}]}
      ok -> ok
    end
  end

  # Serialization-only settings are supplied by the XSLT XML output method.
  # Share the normal encoder's validation, byte accounting and escaping.
  def encode_result(input, limits, layout), do: write(input, [], limits, nil, layout)

  defp write(input, ancestors, limits, config, layout \\ nil) do
    state = %{limits: limits, bytes: 0, nodes: 0, output: [], canonical: config, layout: layout}
    {scope, inherited} = context(ancestors, state)
    result = document(input, state, {scope, Namespaces.initial(), inherited})
    {:ok, Enum.reverse(result.output)}
  catch
    {__MODULE__, error} -> {:error, [error]}
  end

  # Only a selected subtree has ancestors outside the output. Validate their
  # bindings before using them, keeping the nearest xml:* attribute by name.
  defp context([], _), do: {Namespaces.initial(), %{}}

  defp context(ancestors, state) do
    Enum.reduce(ancestors, {Namespaces.initial(), %{}}, fn node, {scope, inherited} ->
      {_, next, _} = resolve(node, scope, state, [:ancestors], false)

      attrs =
        if state.canonical.mode == :inclusive do
          Enum.reduce(node.attributes, inherited, fn
            %Attribute{name: %Name{prefix: "xml", local: key}} = attr, acc ->
              Map.put(acc, key, attr)

            _, acc ->
              acc
          end)
        else
          inherited
        end

      {next, attrs}
    end)
  end

  defp document(
         %Document{
           declaration: decl,
           prolog: before,
           root: %Element{} = root,
           epilog: after_root
         },
         state,
         context
       ) do
    pretty = state.layout && state.layout.indent
    doctype = state.layout && state.layout.doctype

    state = declaration(state, decl)

    state =
      if decl && (pretty || doctype || (state.layout && state.layout.declaration_break)),
        do: put(state, "\n", [:declaration]),
        else: state

    state = sequence(state, before, nil, 0, [:prolog])
    state = if doctype, do: put(state, doctype, [:doctype]), else: state
    state = element(state, root, context, 0, [])
    state = sequence(state, after_root, nil, 0, [:epilog])
    if pretty, do: put(state, "\n", []), else: state
  end

  defp document({:fragment, decl, items}, %{layout: layout} = state, context)
       when is_map(layout) do
    state |> declaration(decl) |> sequence(items, context, 0, [:children])
  end

  defp document(%Element{} = root, state, context), do: element(state, root, context, 0, [])
  defp document(_, _, _), do: fail([], :invalid_root, "expected an XML document or root element")

  defp declaration(state, nil), do: state

  defp declaration(state, %Declaration{version: "1.0", encoding: encoding, standalone: standalone})
       when encoding in [nil, "UTF-8"] and standalone in [nil, true, false] do
    name = if state.layout, do: state.layout.encoding, else: "UTF-8"
    enc = if encoding, do: [" encoding=\"", name, "\""], else: ""

    flag =
      case standalone do
        nil -> ""
        true -> ~s( standalone="yes")
        false -> ~s( standalone="no")
      end

    if state.canonical,
      do: state,
      else: put(state, [~s(<?xml version="1.0"), enc, flag, "?>"], [:declaration])
  end

  defp declaration(_, _), do: invalid([:declaration], "invalid XML 1.0 UTF-8 declaration")

  defp element(state, node, {scope, rendered, inherited}, depth, path) do
    limit(state, :max_depth, depth, path)
    state = count_node(state, path)
    {tag, next, pairs} = resolve(node, scope, state, path, true)
    state = put(state, ["<", tag], path)

    {bindings, visible, attrs} =
      if state.canonical do
        {changes, visible} = C14N.declarations(state.canonical, node, next, rendered, depth)

        limit(
          state,
          :max_attributes,
          length(changes) + max(length(pairs), map_size(inherited)),
          path
        )

        sorted = canonical_attributes(node.attributes, pairs, inherited)
        limit(state, :max_attributes, length(changes) + length(sorted), path)
        {changes, visible, sorted}
      else
        {Enum.sort(node.namespaces), rendered, pairs}
      end

    state =
      Enum.reduce(bindings, state, fn {prefix, uri}, acc ->
        key = if prefix, do: "xmlns:" <> prefix, else: "xmlns"
        attribute(acc, key, uri, [:namespaces | path])
      end)

    state =
      Enum.reduce(attrs, state, fn {key, value, index}, acc ->
        attribute(acc, key, value, [index, :attributes | path])
      end)

    if node.children == [] and is_nil(state.canonical) do
      put(state, "/>", path)
    else
      parent = state.layout
      state = %{state | layout: layout(parent, node)}

      state =
        state
        |> put(">", path)
        |> sequence(node.children, {next, visible, %{}}, depth + 1, [:children | path])
        |> newline(path)
        |> put(["</", tag, ">"], path)

      %{state | layout: parent}
    end
  end

  defp layout(nil, _), do: nil
  defp layout(%{indent: false, cdata: nil} = opts, _), do: opts

  defp layout(opts, node) do
    preserve =
      case Formata.XML.attribute(node, {"http://www.w3.org/XML/1998/namespace", "space"}) do
        "preserve" -> true
        "default" -> false
        _ -> opts.preserve
      end

    # Never introduce extra whitespace into mixed content.
    lines =
      opts.indent and not preserve and
        not Enum.any?(
          node.children,
          &(is_binary(&1) or is_struct(&1, CDATA) or match?({:raw, _}, &1))
        )

    raw = opts.cdata && MapSet.member?(opts.cdata, {node.name.uri, node.name.local})
    %{opts | preserve: preserve, lines: lines, raw_text: raw}
  end

  defp newline(%{layout: %{lines: true}} = state, path), do: put(state, "\n", path)
  defp newline(state, _), do: state

  defp canonical_attributes(attrs, pairs, inherited) do
    explicit = Enum.zip(attrs, pairs)

    remaining =
      Enum.reduce(attrs, inherited, fn
        %Attribute{name: %Name{prefix: "xml", local: key}}, acc -> Map.delete(acc, key)
        _, acc -> acc
      end)

    inherited_pairs =
      for {key, attr} <- remaining, do: {attr, {"xml:" <> key, attr.value, :inherited}}

    (explicit ++ inherited_pairs)
    |> Enum.sort_by(fn {attr, _} -> {attr.name.uri || "", attr.name.local} end)
    |> Enum.map(&elem(&1, 1))
  end

  # Resolve in source order before any filtering or sorting. This enforces
  # the same expanded-name and duplicate checks in both output modes.
  defp resolve(
         %Element{name: name, attributes: attrs, namespaces: ns, children: children},
         scope,
         state,
         path,
         emitting?
       )
       when is_map(ns) and not is_struct(ns) and is_list(attrs) and is_list(children) do
    limit(state, :max_attributes, map_size(ns), path)
    tag = qname(name, if(emitting?, do: state), [:name | path])
    ns_path = [:namespaces | path]

    declarations =
      Enum.map(ns, fn {prefix, uri} ->
        # Exclusive output can omit declarations, even on the selected root.
        check = if is_nil(state.canonical), do: state
        key = namespace_key(prefix, check, ns_path)
        check_text(uri, check, ns_path)

        if state.canonical && not Namespaces.absolute_or_empty?(uri),
          do: fail(ns_path, :invalid_namespace, "canonical XML requires absolute namespace URIs")

        {key, uri}
      end)

    pairs = attributes(attrs, 0, map_size(ns), [], state, path, emitting?)
    raw = Enum.map(pairs, fn {key, value, _} -> {key, value} end)

    case Namespaces.resolve(tag, declarations ++ raw, scope) do
      {:ok, ^name, ^attrs, ^ns, next} -> {tag, next, pairs}
      {:ok, _, _, _, _} -> invalid(path, "XML names disagree with their namespace bindings")
      {:error, code, message} -> fail(path, code, message)
    end
  end

  defp resolve(_, _, _, path, _), do: invalid(path, "invalid XML element")

  defp attributes([], _, _, pairs, _, _, _), do: Enum.reverse(pairs)

  defp attributes(
         [%Attribute{name: name, value: value} | tail],
         index,
         base,
         pairs,
         state,
         path,
         emitting?
       )
       when is_binary(value) do
    attr_path = [index, :attributes | path]
    limit(state, :max_attributes, base + index + 1, attr_path)
    key = qname(name, if(emitting?, do: state), attr_path)
    # Bound temporary qualified names before sorting. This is a local lower
    # bound only, and the writer charges the exact escaped bytes afterwards.
    state =
      if emitting? do
        size = state.bytes + byte_size(key) + byte_size(value) + 4
        limit(state, :max_bytes, size, attr_path)
        %{state | bytes: size}
      else
        check_text(value, nil, attr_path)
        state
      end

    attributes(tail, index + 1, base, [{key, value, index} | pairs], state, path, emitting?)
  end

  defp attributes(_, index, _, _, _, path, _),
    do: invalid([index, :attributes | path], "invalid XML attribute")

  defp qname(%Name{local: local, prefix: nil}, state, path), do: ncname(local, state, path)

  defp qname(%Name{local: local, prefix: prefix}, state, path) do
    ncname(prefix, state, path) <> ":" <> ncname(local, state, path)
  end

  defp qname(_, _, path), do: invalid(path, "expected an XML name")

  defp namespace_key(nil, _, _), do: "xmlns"
  defp namespace_key(prefix, state, path), do: "xmlns:" <> ncname(prefix, state, path)

  defp ncname(name, state, path) when is_binary(name) do
    if state, do: limit(state, :max_bytes, state.bytes + byte_size(name), path)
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

  # A change of escaping mode does not create another XPath text node.
  defp sequence(
         %{layout: %{allow_raw: true}} = state,
         [item | _] = items,
         scope,
         depth,
         path,
         index
       )
       when is_binary(item) or
              (is_tuple(item) and tuple_size(item) == 2 and elem(item, 0) == :raw) do
    state = count_node(state, [index | path])
    {state, rest} = text_runs(state, items, [index | path])
    sequence(state, rest, scope, depth, path, index + 1)
  end

  defp sequence(state, [item | rest], scope, depth, path, index) do
    state = child(newline(state, path), item, scope, depth, [index | path])
    sequence(state, rest, scope, depth, path, index + 1)
  end

  defp sequence(_, _, _, _, path, _), do: invalid(path, "expected a list of XML nodes")

  defp child(state, %Comment{value: value}, _, _, path) do
    state = count_node(state, path)
    omit = match?(%{with_comments: false}, state.canonical)
    raw(value, ["--", "\r"], if(not omit, do: state), path)
    if String.ends_with?(value, "-"), do: invalid(path, "XML comments cannot end with a hyphen")
    if omit, do: state, else: misc(state, ["<!--", value, "-->"], path)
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

    misc(state, ["<?", target, if(data == "", do: "", else: " "), data, "?>"], path)
  end

  defp child(_, _, nil, _, path),
    do: invalid(path, "only comments and processing instructions may surround the root")

  defp child(state, %Element{} = node, scope, depth, path),
    do: element(state, node, scope, depth, path)

  defp child(state, %CDATA{value: value}, _, _, path) do
    state = count_node(state, path)
    raw(value, ["]]>", "\r"], state, path)

    if state.canonical,
      do: escape_value(state, value, :text, path),
      else: put(state, ["<![CDATA[", value, "]]>"], path)
  end

  defp child(state, value, _, _, path) when is_binary(value) do
    state |> count_node(path) |> text(value, path)
  end

  defp child(_, _, _, _, path), do: invalid(path, "invalid XML child node")

  defp text_runs(state, [{:raw, text} | rest], path) do
    check_text(text, state, path)
    text_runs(put(state, text, path), rest, path)
  end

  defp text_runs(state, [value | rest], path) when is_binary(value),
    do: text_runs(text(state, value, path), rest, path)

  defp text_runs(state, rest, _), do: {state, rest}

  defp text(%{layout: %{raw_text: true}} = state, value, path) do
    check_text(value, state, path)
    state |> put("<![CDATA[", path) |> characters(value, :cdata, path) |> put("]]>", path)
  end

  defp text(state, value, path), do: escaped(state, value, :text, path)

  # A CDATA terminator can straddle an escape chunk. If it would, move it
  # wholly into the next chunk. Literal CR needs a reference outside CDATA.
  defp cdata(state, <<_::binary-size(8190), window::binary-size(4), _::binary>> = text, path) do
    size =
      case :binary.match(window, "]]>") do
        {at, _} -> 8190 + at
        :nomatch -> 8192
      end

    <<chunk::binary-size(^size), rest::binary>> = text
    state |> put(escape_cdata(chunk), path) |> cdata(rest, path)
  end

  defp cdata(state, text, path), do: put(state, escape_cdata(text), path)

  defp escape_cdata(value) do
    :binary.replace(
      value,
      ["]]>", "\r"],
      fn
        "]]>" -> "]]]]><![CDATA[>"
        "\r" -> "]]>&#xD;<![CDATA["
      end,
      [:global]
    )
  end

  defp misc(%{canonical: nil, layout: nil} = state, data, path), do: put(state, data, path)
  defp misc(%{layout: %{indent: false}} = state, data, path), do: put(state, data, path)
  defp misc(state, data, [_, :prolog] = path), do: put(state, [data, "\n"], path)
  defp misc(state, data, [_, :epilog] = path), do: put(state, ["\n", data], path)
  defp misc(state, data, path), do: put(state, data, path)

  # Literal CR is normalized to LF before parsing. Raw sections cannot use a
  # character reference to preserve it without changing the node's contents.
  defp raw(value, forbidden, state, path) do
    check_text(value, state, path)
    if String.contains?(value, forbidden), do: invalid(path, "invalid XML raw content")
  end

  defp check_text(value, state, path) when is_binary(value) do
    if state, do: limit(state, :max_bytes, state.bytes + byte_size(value), path)
    if not Syntax.valid_chars?(value), do: invalid(path, "invalid XML 1.0 character or UTF-8")
  end

  defp check_text(_, _, path), do: invalid(path, "expected XML text as a UTF-8 binary")

  defp escaped(state, value, mode, path) do
    check_text(value, state, path)

    characters(state, value, mode, path)
  end

  # Only text and attribute values can contain character references.
  # Split runs here so the normal escaping pass never quotes a reference.
  defp characters(%{layout: %{repertoire: max}} = state, value, mode, path) when is_integer(max),
    do: representable(value, value, max, state, mode, path)

  defp characters(state, value, mode, path), do: escaped_run(state, value, mode, path)

  defp representable(<<c::utf8, rest::binary>>, run, max, state, mode, path) when c <= max,
    do: representable(rest, run, max, state, mode, path)

  defp representable(<<_::utf8, _::binary>> = input, run, max, state, mode, path) do
    text = binary_part(run, 0, byte_size(run) - byte_size(input))
    state = escaped_run(state, text, mode, path)
    state = if mode == :cdata, do: put(state, "]]>", path), else: state
    references(input, max, state, mode, path, "")
  end

  defp representable(<<>>, run, _, state, mode, path), do: escaped_run(state, run, mode, path)

  # Bound both the escape buffer and the number of iodata chunks retained
  # for long runs outside the requested repertoire.
  defp references(input, max, state, mode, path, acc) when byte_size(acc) >= 4096,
    do: references(input, max, put(state, acc, path), mode, path, "")

  defp references(<<c::utf8, rest::binary>>, max, state, mode, path, acc) when c > max,
    do:
      references(
        rest,
        max,
        state,
        mode,
        path,
        <<acc::binary, "&#", Integer.to_string(c)::binary, ";">>
      )

  defp references(rest, max, state, mode, path, acc) do
    state = put(state, acc, path)
    state = if mode == :cdata, do: put(state, "<![CDATA[", path), else: state
    representable(rest, rest, max, state, mode, path)
  end

  defp escaped_run(state, "", _, _), do: state
  defp escaped_run(state, value, :cdata, path), do: cdata(state, value, path)
  defp escaped_run(state, value, mode, path), do: escape_value(state, value, mode, path)

  defp escape_value(state, value, mode, path) do
    pattern =
      cond do
        mode == :text -> ["&", "<", ">", "\r"]
        state.canonical -> ["&", "<", "\r", "\n", "\t", "\""]
        true -> ["&", "<", ">", "\r", "\n", "\t", "\""]
      end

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
