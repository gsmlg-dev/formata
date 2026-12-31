defmodule Formata.XML.XSLT.Result do
  @moduledoc false
  alias Formata.XML.{
    Attribute,
    Comment,
    Declaration,
    Document,
    Element,
    Name,
    Namespaces,
    ProcessingInstruction,
    Syntax
  }

  alias Formata.XML.XPath.{Budget, Namespace}
  alias Formata.XML.XSLT.Compiler
  import Formata.XML.XSLT, only: [fail: 2, fail: 3]

  # Hold each element open while its template runs. Attribute and namespace
  # instructions can be nested in loops or template calls, but must precede
  # child content. Text is joined once when the frame closes.
  def root, do: %{name: nil, items: [], scope: Namespaces.initial(), depth: -1, text_bytes: 0}

  def document(items, output) do
    items = Enum.reject(items, &(is_binary(&1) and Compiler.whitespace?(&1)))
    {before, rest} = Enum.split_while(items, &misc?/1)

    case rest do
      [%Element{} = root | tail] ->
        unless Enum.all?(tail, &misc?/1), do: bad_root()
        %Document{root: root, prolog: before, epilog: tail, declaration: declaration(output)}

      _ ->
        bad_root()
    end
  end

  defp misc?(node), do: is_struct(node, Comment) or is_struct(node, ProcessingInstruction)
  defp bad_root, do: fail(:invalid_result, "XSLT result must contain one document element")
  def declaration(%{"omit-xml-declaration" => "yes"}), do: nil

  def declaration(output) do
    flag =
      case output["standalone"] do
        nil -> nil
        v -> v == "yes"
      end

    %Declaration{encoding: "UTF-8", standalone: flag}
  end

  def open(state, name, ns) do
    parent = state.frame
    depth = parent.depth + 1
    limit(state, :max_depth, depth)

    bindings =
      cond do
        name.uri != nil -> Map.put(ns, name.prefix, name.uri)
        parent.scope[nil] != nil -> Map.put(ns, nil, "")
        true -> Map.delete(ns, nil)
      end

    local = Map.reject(bindings, fn {p, u} -> parent.scope[p] == u end)
    scope = Map.merge(parent.scope, local)
    scope = if scope[nil] == "", do: Map.delete(scope, nil), else: scope
    limit(state, :max_attributes, map_size(local))

    state =
      Enum.reduce(local, state, fn {p, u}, state ->
        bytes(state, byte_size(p || "") + byte_size(u))
      end)

    frame = %{
      name: name,
      ns: local,
      bindings: bindings,
      scope: scope,
      items: [],
      attrs: %{},
      order: [],
      depth: depth,
      text_bytes: 0
    }

    charge(%{state | frame: frame}, size(name))
  end

  def close(state, parent) do
    f = state.frame
    attrs = Enum.reverse(f.order) |> Enum.map(&Map.fetch!(f.attrs, &1))
    element = %Element{name: f.name, namespaces: f.ns, attributes: attrs, children: children(f)}
    append(%{state | frame: parent}, element)
  end

  # XSLT 1.0 §7.5 (E25). An element can shadow inherited bindings,
  # but cannot replace its own, even when serialization elides a duplicate
  # declaration. Namespace nodes must precede both attributes and children.
  def namespace(%{frame: f} = state, %Namespace{prefix: p, uri: uri}) do
    if is_nil(f.name) or f.items != [] or f.order != [],
      do: fail(:late_namespace, "namespace must precede attributes and children in an element")

    prefix = if p != "", do: p
    size = byte_size(p) + byte_size(uri)

    cond do
      f.scope[prefix] == uri ->
        f = %{f | bindings: Map.put(f.bindings, prefix, uri)}
        Budget.charge(%{state | frame: f}, 1 + div(size, 256))

      f.bindings[prefix] not in [nil, ""] or (is_nil(prefix) and is_nil(f.name.uri)) ->
        fail(:invalid_namespace, "conflicting result namespace", %{prefix: p})

      true ->
        Budget.check(state, :max_string_bytes, byte_size(uri))
        ns = Map.put(f.ns, prefix, uri)
        limit(state, :max_attributes, map_size(ns))

        f = %{
          f
          | bindings: Map.put(f.bindings, prefix, uri),
            ns: ns,
            scope: Map.put(f.scope, prefix, uri)
        }

        bytes(%{state | frame: f}, size)
    end
  end

  def attribute(%{frame: f} = state, _, _) when is_nil(f.name) or f.items != [] do
    if state.limits.compatibility == :xalan,
      do: Budget.charge(state),
      else: fail(:late_attribute, "attribute must precede child content in an element")
  end

  def attribute(%{frame: f} = state, %Name{} = name, value) do
    if name.prefix == "xmlns" or (is_nil(name.prefix) and name.local == "xmlns"),
      do: fail(:invalid_name, "cannot construct xmlns attribute")

    Budget.check(state, :max_string_bytes, byte_size(value))
    prior = map_size(f.ns)
    {name, f} = binding(name, f)
    state = if map_size(f.ns) > prior, do: bytes(state, byte_size(name.uri)), else: state
    key = {name.uri, name.local}
    order = if is_map_key(f.attrs, key), do: f.order, else: [key | f.order]
    attrs = Map.put(f.attrs, key, %Attribute{name: name, value: value})
    limit(state, :max_attributes, map_size(attrs) + map_size(f.ns))
    bytes(%{state | frame: %{f | attrs: attrs, order: order}}, size(name) + byte_size(value))
  end

  defp binding(%Name{uri: nil} = name, f), do: {name, f}

  defp binding(%Name{uri: uri, prefix: prefix} = name, f) do
    prefix =
      cond do
        uri == Namespaces.initial()["xml"] -> "xml"
        prefix && f.scope[prefix] in [nil, uri] -> prefix
        true -> Enum.find_value(f.scope, fn {p, u} -> if u == uri, do: p end) || fresh(f.scope, 1)
      end

    f =
      if f.scope[prefix] == uri,
        do: f,
        else: %{f | ns: Map.put(f.ns, prefix, uri), scope: Map.put(f.scope, prefix, uri)}

    {%{name | prefix: prefix}, f}
  end

  defp fresh(scope, i) do
    key = "ns" <> Integer.to_string(i)
    if is_map_key(scope, key), do: fresh(scope, i + 1), else: key
  end

  def emit(state, ""), do: state
  def emit(state, {:raw, ""}), do: state

  def emit(state, {:raw, text} = item) when is_binary(text),
    do: append_text(state, item, byte_size(text))

  def emit(state, text) when is_binary(text), do: append_text(state, text, byte_size(text))

  def emit(state, %Comment{value: value} = node) do
    Budget.check(state, :max_string_bytes, byte_size(value))

    if String.contains?(value, "\r"),
      do: fail(:invalid_result, "invalid XML comment content")

    value =
      cond do
        not String.contains?(value, "--") and not String.ends_with?(value, "-") -> value
        state.limits.compatibility == :xalan -> repair_comment(value, "")
        true -> fail(:invalid_result, "invalid XML comment content")
      end

    Budget.check(state, :max_string_bytes, byte_size(value))
    append(charge(state, byte_size(value)), %{node | value: value})
  end

  def emit(state, %ProcessingInstruction{target: t, data: data} = node) do
    Budget.check(state, :max_string_bytes, byte_size(data))

    cond do
      not Syntax.valid_ncname?(t) or String.downcase(t, :ascii) == "xml" ->
        if state.limits.compatibility == :xalan,
          do: Budget.charge(state),
          else: fail(:invalid_result, "invalid XML processing instruction")

      String.contains?(data, "\r") or String.starts_with?(data, [" ", "\t", "\n"]) or
          (state.limits.compatibility != :xalan and String.contains?(data, "?>")) ->
        fail(:invalid_result, "invalid XML processing instruction")

      true ->
        data =
          if state.limits.compatibility == :xalan,
            do: :binary.replace(data, "?>", "? >", [:global]),
            else: data

        Budget.check(state, :max_string_bytes, byte_size(data))
        append(charge(state, byte_size(t) + byte_size(data)), %{node | data: data})
    end
  end

  # A run of three hyphens has two overlapping pairs. Retain the second
  # hyphen for the next step to handle every pair and the final hyphen.
  defp repair_comment("--" <> _ = text, acc) do
    <<?-, rest::binary>> = text
    repair_comment(rest, <<acc::binary, "- ">>)
  end

  defp repair_comment("-", acc), do: <<acc::binary, "- ">>
  defp repair_comment("", acc), do: acc

  defp repair_comment(<<c, rest::binary>>, acc),
    do: repair_comment(rest, <<acc::binary, c>>)

  # A change of escaping is a serialization boundary, not a new text node.
  # Limit the entire run before joining chunks.
  defp append_text(%{frame: frame} = state, item, n) do
    size = frame.text_bytes + n
    Budget.check(state, :max_string_bytes, size)
    state = if frame.text_bytes == 0, do: charge(state, n), else: bytes(state, n)
    %{state | frame: %{frame | items: [item | frame.items], text_bytes: size}}
  end

  def children(frame), do: merge(frame.items, [], [])
  defp merge([text | tail], run, acc) when is_binary(text), do: merge(tail, [text | run], acc)
  defp merge([item | tail], run, acc), do: merge(tail, [], [item | flush(run, acc)])
  defp merge([], run, acc), do: flush(run, acc)
  defp flush([], acc), do: acc
  defp flush([one], acc), do: [one | acc]
  defp flush(run, acc), do: [IO.iodata_to_binary(run) | acc]

  defp append(%{frame: f} = state, node),
    do: %{state | frame: %{f | items: [node | f.items], text_bytes: 0}}

  defp size(%Name{} = n), do: byte_size(n.local) + byte_size(n.prefix || "")

  defp charge(state, n) do
    count = state.built + 1
    limit(state, :max_nodes, count)
    bytes(%{state | built: count}, n)
  end

  defp bytes(state, n) do
    key = if state.temporary, do: :temp_bytes, else: :bytes
    count = Map.fetch!(state, key) + n
    limit(state, :max_output_bytes, count)
    Budget.charge(Map.put(state, key, count), 1 + div(n, 256))
  end

  def limit(state, key, n) do
    max = Map.fetch!(state.limits, key)

    if n > max,
      do: fail(:limit_exceeded, "XSLT #{key} exceeded", %{limit: key, max: max, actual: n})
  end
end
