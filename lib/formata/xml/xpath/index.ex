defmodule Formata.XML.XPath.Index do
  @moduledoc false

  alias Formata.XML.{
    Attribute,
    CDATA,
    Comment,
    Document,
    Element,
    Name,
    Namespaces,
    ProcessingInstruction,
    Syntax
  }

  alias Formata.XML.DTD.AST
  alias Formata.XML.XPath.{Budget, Namespace}

  # One entry per occurrence, numbered in document order. When requested,
  # namespace nodes precede attributes, which precede children.
  # The half-open interval [id, stop) covers the entire subtree.
  # Storing a previous sibling index avoids rescanning wide sibling lists.
  defmodule Entry do
    @moduledoc false
    defstruct [:node, :parent, :previous, :first_attribute, :first_child, :stop]
  end

  # XSLT can load documents while evaluating an expression. Keep each local
  # tuple intact and assign a disjoint range of integers in first-load order.
  # 48 bits comfortably cover any tuple offset. The principal document and
  # standalone XPath retain their existing occurrence IDs.
  @stride Bitwise.bsl(1, 48)

  def forest(index, ids), do: %{0 => {index, ids}}

  def append(forest, index, ids) do
    base = map_size(forest) * @stride
    ids = Map.new(ids, fn {name, id} -> {name, base + id} end)
    {Map.put(forest, base, {index, ids}), base}
  end

  def root(id), do: id - rem(id, @stride)
  def ids(forest, id), do: elem(Map.fetch!(forest, root(id)), 1)

  # A nested expression may have loaded a document since the caller's
  # context was created. Read the latest index from the threaded state.
  def current(_, %{index: index}), do: index
  def current(%{index: index}, _), do: index

  defp local(forest, id) do
    base = root(id)
    {index, _} = Map.fetch!(forest, base)
    {index, id - base, base}
  end

  def build(%Element{} = root, budget), do: build_document(%Document{root: root}, 1, budget)

  def build(%Document{} = doc, budget), do: build_document(doc, 0, budget)
  def build(_, _), do: invalid()

  defp build_document(
         %Document{root: %Element{} = root, doctype: doctype, prolog: before, epilog: after_root} =
           doc,
         initial_id,
         budget
       )
       when is_list(before) and is_list(after_root) do
    budget =
      Map.merge(%{scope: Namespaces.initial(), ids: %{}, id_attributes: MapSet.new()}, budget)

    inherited = budget.scope

    scope =
      cond do
        is_nil(inherited) -> nil
        initial_id == 1 -> namespace_scope(detached_bindings(root, budget), inherited)
        true -> namespace_scope(%{}, inherited)
      end

    budget = dtd_ids(doctype, %{budget | scope: scope})

    Budget.check(budget, :max_nodes, 1)
    {prolog, prev, next, budget} = sequence(before, :misc, 0, nil, 1, budget, [])
    {tree, stop, budget} = visit(root, 0, prev, next, budget)
    {epilog, _, stop, budget} = sequence(after_root, :misc, 0, next, stop, budget, [])
    first = %Entry{node: doc, first_child: 1, stop: stop}

    {List.to_tuple(List.flatten([first, prolog, tree, epilog])), initial_id,
     Map.delete(%{budget | scope: inherited}, :dtd_ids)}
  end

  defp build_document(_, _, _), do: invalid()

  # DTD types are scoped to this document and the lexical names used in it.
  # Keep non-ID declarations as well: a later declaration cannot override
  # the first one for the same element and attribute.
  defp dtd_ids(nil, budget), do: budget

  defp dtd_ids(%AST{declarations: declarations}, budget),
    do: dtd_ids(declarations, %{}, budget)

  defp dtd_ids(_, _), do: invalid()

  defp dtd_ids([], ids, budget), do: Map.put(budget, :dtd_ids, ids)

  defp dtd_ids([%AST.Attribute{element: tag, name: name, type: type} | rest], ids, budget)
       when is_binary(tag) and is_binary(name) do
    budget = Budget.charge(budget, 1 + div(byte_size(tag) + byte_size(name), 256))
    element = lexical_name(tag)
    types = Map.get(ids, element, %{})
    types = Map.put_new(types, lexical_name(name), type == :id)
    dtd_ids(rest, Map.put(ids, element, types), budget)
  end

  defp dtd_ids([node | rest], ids, budget)
       when is_struct(node, AST.Element) or is_struct(node, AST.Entity),
       do: dtd_ids(rest, ids, Budget.charge(budget))

  defp dtd_ids(_, _, _), do: invalid()

  defp lexical_name(value) do
    {prefix, local} =
      case :binary.split(value, ":") do
        [local] -> {nil, local}
        [prefix, local] -> {prefix, local}
      end

    if (is_nil(prefix) or Syntax.valid_ncname?(prefix)) and Syntax.valid_ncname?(local),
      do: {prefix, local},
      else: invalid()
  end

  defp declared_types(%{dtd_ids: ids}, name), do: Map.get(ids, {name.prefix, name.local}, %{})
  defp declared_types(_, _), do: %{}

  # A detached element retains expanded names, but not declarations made
  # on ancestors. Recover only bindings used by this element and its own
  # attributes. Never add declarations to the caller's original AST.
  defp detached_bindings(
         %Element{name: %Name{} = name, attributes: attrs, namespaces: local},
         budget
       )
       when is_list(attrs) and is_map(local) and not is_struct(local) do
    Budget.check(budget, :max_nodes, 1 + map_size(local))

    attrs
    |> bind_attributes(bind(local, name), 2, budget)
    |> Map.drop(Map.keys(local))
  end

  defp detached_bindings(_, _), do: invalid()

  defp bind_attributes([], scope, _, _), do: scope

  defp bind_attributes([%Attribute{name: %Name{} = attr} | rest], scope, count, budget) do
    Budget.check(budget, :max_nodes, count + 1)
    scope = if is_nil(attr.prefix), do: scope, else: bind(scope, attr)
    bind_attributes(rest, scope, count + 1, budget)
  end

  defp bind_attributes(_, _, _, _), do: invalid()

  defp bind(scope, %Name{uri: nil, prefix: nil}), do: scope

  defp bind(scope, %Name{uri: uri, prefix: prefix}) when is_binary(uri) and uri != "" do
    case Map.fetch(scope, prefix) do
      {:ok, ^uri} -> scope
      :error -> Map.put(scope, prefix, uri)
      _ -> invalid()
    end
  end

  defp bind(_, _), do: invalid()

  def node_at(index, id) when is_tuple(index), do: elem(index, id).node

  def node_at(forest, id) do
    {index, offset, _} = local(forest, id)
    node_at(index, offset)
  end

  def subtree_end(index, id), do: link(index, id, :stop)
  def parent(index, id), do: link(index, id, :parent)
  def previous(index, id), do: link(index, id, :previous)

  defp link(index, id, field) when is_tuple(index), do: Map.fetch!(elem(index, id), field)

  defp link(forest, id, field) do
    {index, offset, base} = local(forest, id)
    if target = link(index, offset, field), do: base + target
  end

  defp visit(
         %Element{name: %Name{} = name, children: kids, attributes: attrs} = node,
         parent,
         prev,
         id,
         budget
       )
       when is_list(kids) and is_list(attrs) do
    Budget.check(budget, :max_nodes, id + 1)
    validate_name(name)
    inherited = budget.scope
    {bindings, start, budget} = namespaces(node, id, budget)
    types = declared_types(budget, name)

    {attributes, _, first, budget} =
      sequence(attrs, {:attributes, types}, id, nil, start, budget, [])

    {children, _, stop, budget} = sequence(kids, :children, id, nil, first, budget, [])

    entry = %Entry{
      node: node,
      parent: parent,
      previous: prev,
      first_attribute: start,
      first_child: first,
      stop: stop
    }

    {[entry, bindings, attributes, children], stop, %{budget | scope: inherited}}
  end

  defp visit(_, _, _, _, _), do: invalid()

  # Expand declarations only for queries that can visit namespace nodes.
  # Each element owns its namespace nodes, even for inherited bindings.
  defp namespaces(_, id, %{scope: nil} = budget), do: {[], id + 1, budget}

  defp namespaces(%Element{namespaces: local}, id, budget)
       when is_map(local) and not is_struct(local) do
    Budget.check(budget, :max_nodes, id + map_size(local))

    scope =
      if map_size(local) == 0,
        do: budget.scope,
        else: namespace_scope(local, elem(budget.scope, 0))

    {bindings, nodes} = scope
    start = id + 1 + map_size(bindings)
    Budget.check(budget, :max_nodes, start)

    entries =
      Enum.with_index(nodes, fn node, offset ->
        slot = id + 2 + offset
        %Entry{node: node, parent: id, first_child: slot, stop: slot}
      end)

    {entries, start, %{budget | scope: scope}}
  end

  defp namespaces(_, _, _), do: invalid()

  # Only a changed scope needs resolution and sorting. The immutable node
  # values are shared, while every owner gets its own occurrence IDs.
  defp namespace_scope(local, inherited) do
    declarations =
      Enum.map(local, fn
        {prefix, uri} when is_binary(uri) ->
          validate_text(uri)

          cond do
            is_nil(prefix) -> {"xmlns", uri}
            Syntax.valid_ncname?(prefix) -> {"xmlns:" <> prefix, uri}
            true -> invalid()
          end

        _ ->
          invalid()
      end)

    scope =
      case Namespaces.resolve("r", declarations, inherited) do
        {:ok, _, _, _, scope} -> scope
        _ -> invalid()
      end

    nodes =
      for {prefix, uri} <- Enum.sort(scope),
          do: %Namespace{prefix: prefix || "", uri: uri}

    {scope, nodes}
  end

  defp sequence([], _, _, prev, id, budget, acc), do: {Enum.reverse(acc), prev, id, budget}

  defp sequence([node | rest], kind, parent, prev, id, budget, acc)
       when kind == :children and (is_binary(node) or is_struct(node, CDATA)) do
    {text, tail, budget} = text_run([node | rest], [], 0, budget)

    if text == "" do
      sequence(tail, kind, parent, prev, id, budget, acc)
    else
      budget =
        case budget do
          %{max_text_size: max} when byte_size(text) > max ->
            %{budget | max_text_size: byte_size(text)}

          _ ->
            budget
        end

      leaf(text, tail, kind, parent, prev, id, budget, acc)
    end
  end

  defp sequence([%Element{} = node | rest], :children, parent, prev, id, budget, acc) do
    {tree, stop, budget} = visit(node, parent, prev, id, budget)
    sequence(rest, :children, parent, id, stop, budget, [tree | acc])
  end

  defp sequence([node | rest], kind, parent, prev, id, budget, acc) do
    budget =
      case {kind, node} do
        {{:attributes, types}, %Attribute{name: %Name{} = name, value: value}} ->
          validate_name(name)
          validate_text(value)
          register_id(name, value, types, parent, budget)

        {k, %Comment{value: value}} when k in [:misc, :children] ->
          validate_text(value)
          budget

        {k, %ProcessingInstruction{target: target, data: data}} when k in [:misc, :children] ->
          validate_text(target)
          validate_text(data)
          budget

        _ ->
          invalid()
      end

    leaf(node, rest, kind, parent, prev, id, budget, acc)
  end

  defp sequence(_, _, _, _, _, _, _), do: invalid()

  @xml_id {"http://www.w3.org/XML/1998/namespace", "id"}
  defp register_id(name, value, types, parent, budget) do
    key = {name.uri, name.local}

    if key == @xml_id or MapSet.member?(budget.id_attributes, key) or
         (map_size(types) > 0 and Map.get(types, {name.prefix, name.local}, false)) do
      value = trim_xml_space(value)
      valid = if key == @xml_id, do: Syntax.valid_ncname?(value), else: Syntax.valid_name?(value)
      if valid, do: %{budget | ids: Map.put_new(budget.ids, value, parent)}, else: budget
    else
      budget
    end
  end

  defp trim_xml_space(<<c, rest::binary>>) when c in [9, 10, 13, 32], do: trim_xml_space(rest)
  defp trim_xml_space(value), do: trim_tail(value, byte_size(value))

  defp trim_tail(value, n) do
    if n > 0 and :binary.at(value, n - 1) in [9, 10, 13, 32],
      do: trim_tail(value, n - 1),
      else: binary_part(value, 0, n)
  end

  defp leaf(node, rest, kind, parent, prev, id, budget, acc) do
    Budget.check(budget, :max_nodes, id + 1)
    entry = %Entry{node: node, parent: parent, previous: prev, first_child: id + 1, stop: id + 1}
    sequence(rest, kind, parent, id, id + 1, budget, [entry | acc])
  end

  # XPath 1.0 §5.7 joins text on both sides of a CDATA boundary. The
  # original element in the document remains untouched.
  defp text_run([%CDATA{value: value} | rest], acc, size, budget) when is_binary(value),
    do: text_run([value | rest], acc, size, budget)

  defp text_run([%CDATA{} | _], _, _, _), do: invalid()

  defp text_run([value | rest], acc, size, budget) when is_binary(value) do
    size = size + byte_size(value)
    Budget.check(budget, :max_string_bytes, size)
    validate_text(value)
    text_run(rest, [value | acc], size, Budget.charge(budget))
  end

  defp text_run(rest, [one], _, budget), do: {one, rest, budget}
  defp text_run(rest, acc, _, budget), do: {IO.iodata_to_binary(Enum.reverse(acc)), rest, budget}

  defp validate_name(%Name{local: local, uri: uri, prefix: prefix}) do
    unless is_binary(local) and Syntax.valid_ncname?(local) and
             (is_nil(prefix) or (is_binary(prefix) and Syntax.valid_ncname?(prefix))) and
             (is_nil(uri) or is_binary(uri)),
           do: invalid()
  end

  def validate_text(value) when is_binary(value) do
    unless Syntax.valid_chars?(value), do: invalid()
  end

  def validate_text(_), do: invalid()

  defp invalid,
    do:
      throw(
        {:xpath_error, :invalid_context, "expected an XML document or element with valid nodes",
         %{}}
      )

  def string(forest, id, budget) when is_map(forest) do
    {index, offset, _} = local(forest, id)
    string(index, offset, budget)
  end

  def string(index, id, budget) do
    entry = elem(index, id)

    case entry.node do
      %Namespace{uri: uri} ->
        {uri, Budget.string(budget, uri)}

      %Attribute{value: value} ->
        {value, Budget.string(budget, value)}

      %Comment{value: value} ->
        {value, Budget.string(budget, value)}

      %ProcessingInstruction{data: data} ->
        {data, Budget.string(budget, data)}

      text when is_binary(text) ->
        {text, Budget.string(budget, text)}

      _ ->
        budget = Budget.charge(budget, entry.stop - entry.first_child)
        collect_text(index, entry.first_child, entry.stop, [], 0, budget)
    end
  end

  defp collect_text(_, stop, stop, acc, _, budget) do
    result =
      case acc do
        [one] -> one
        _ -> IO.iodata_to_binary(Enum.reverse(acc))
      end

    {result, Budget.string(budget, result)}
  end

  defp collect_text(index, id, stop, acc, bytes, budget) do
    case elem(index, id) do
      %Entry{node: text} when is_binary(text) ->
        size = bytes + byte_size(text)
        Budget.check(budget, :max_string_bytes, size)
        collect_text(index, id + 1, stop, [text | acc], size, budget)

      entry ->
        collect_text(index, entry.first_child, stop, acc, bytes, budget)
    end
  end

  def language(_, nil, budget), do: {nil, budget}

  def language(forest, id, budget) when is_map(forest) do
    {index, offset, _} = local(forest, id)
    language(index, offset, budget)
  end

  def language(index, id, budget) do
    entry = elem(index, id)
    budget = Budget.charge(budget, entry.first_child - id)

    case find_lang(index, entry.first_attribute || entry.first_child, entry.first_child) do
      nil -> language(index, entry.parent, budget)
      value -> {value, Budget.string(budget, value)}
    end
  end

  defp find_lang(_, stop, stop), do: nil

  defp find_lang(index, id, stop) do
    case node_at(index, id) do
      %Attribute{
        name: %Name{local: "lang", uri: "http://www.w3.org/XML/1998/namespace"},
        value: value
      } ->
        value

      _ ->
        find_lang(index, id + 1, stop)
    end
  end

  # Materialize candidates in axis order so reverse-axis predicates see
  # the closest preceding node first. Exclude attributes from tree axes.
  # A leading literal [1] needs only the first *matching* candidate.
  def select(index, id, axis, test, budget, take \\ :all)

  def select(forest, id, axis, test, budget, take) when is_map(forest) do
    {index, offset, base} = local(forest, id)
    {ids, budget} = select(index, offset, axis, test, budget, take)
    if base == 0, do: {ids, budget}, else: {Enum.map(ids, &(&1 + base)), budget}
  end

  def select(index, id, axis, test, budget, take) do
    entry = elem(index, id)
    budget = Budget.charge(budget)

    case axis do
      :self ->
        one(entry.node, id, test, budget)

      :parent when is_nil(entry.parent) ->
        {[], budget}

      :parent ->
        one(node_at(index, entry.parent), entry.parent, test, budget)

      :namespace when is_struct(entry.node, Element) ->
        scan(index, id + 1, entry.first_attribute, :namespace, test, budget, [], take)

      :attribute when is_struct(entry.node, Element) ->
        scan(index, entry.first_attribute, entry.first_child, :attribute, test, budget, [], take)

      axis when axis in [:attribute, :namespace] ->
        {[], budget}

      :child ->
        scan(index, entry.first_child, entry.stop, :child, test, budget, [], take)

      :descendant ->
        scan(index, entry.first_child, entry.stop, :forward, test, budget, [], take)

      :descendant_or_self ->
        first = if matches?(entry.node, test, :element), do: [id], else: []
        scan(index, entry.first_child, entry.stop, :forward, test, budget, first, take)

      :following ->
        scan(index, entry.stop, tuple_size(index), :forward, test, budget, [], take)

      :preceding ->
        scan(index, id - 1, -1, {:preceding, id}, test, budget, [], take)

      :ancestor ->
        scan(index, entry.parent, nil, :ancestor, test, budget, [], take)

      :ancestor_or_self ->
        scan(index, id, nil, :ancestor, test, budget, [], take)

      _
      when is_nil(entry.parent) or is_struct(entry.node, Attribute) or
             is_struct(entry.node, Namespace) ->
        {[], budget}

      :preceding_sibling ->
        scan(index, entry.previous, nil, :previous, test, budget, [], take)

      :following_sibling ->
        scan(index, entry.stop, elem(index, entry.parent).stop, :child, test, budget, [], take)
    end
  end

  defp one(node, id, test, budget) do
    if matches?(node, test, :element), do: {[id], budget}, else: {[], budget}
  end

  defp scan(_, _, _, _, _, budget, [_] = acc, :first), do: {acc, budget}
  defp scan(_, stop, stop, _, _, budget, acc, _), do: {Enum.reverse(acc), budget}

  defp scan(index, id, stop, mode, test, budget, acc, take) do
    entry = elem(index, id)

    {next, cost, include} = advance(index, id, entry, mode)
    acc = if include and matches?(entry.node, test, mode), do: [id | acc], else: acc
    scan(index, next, stop, mode, test, Budget.charge(budget, cost), acc, take)
  end

  # A tree axis can jump over all attributes and namespace nodes of
  # one owner. Charge the covered positions as before, even on a jump.
  defp advance(index, id, entry, :forward) do
    if is_struct(entry.node, Attribute) or is_struct(entry.node, Namespace) do
      next = elem(index, entry.parent).first_child
      {next, next - id, false}
    else
      {entry.first_child, entry.first_child - id, true}
    end
  end

  defp advance(_, id, entry, {:preceding, start}) do
    if is_struct(entry.node, Attribute) or is_struct(entry.node, Namespace),
      do: {entry.parent, id - entry.parent, false},
      else: {id - 1, 1, entry.stop <= start}
  end

  defp advance(_, _, entry, :child), do: {entry.stop, 1, true}
  defp advance(_, _, entry, :ancestor), do: {entry.parent, 1, true}
  defp advance(_, _, entry, :previous), do: {entry.previous, 1, true}
  defp advance(_, id, _, _), do: {id + 1, 1, true}

  defp matches?(_, :node, _), do: true
  defp matches?(value, :text, _), do: is_binary(value)
  defp matches?(%Comment{}, :comment, _), do: true
  defp matches?(%ProcessingInstruction{}, :processing_instruction, _), do: true
  defp matches?(%ProcessingInstruction{target: t}, {:processing_instruction, t}, _), do: true
  defp matches?(%Namespace{}, :any, :namespace), do: true
  defp matches?(%Namespace{prefix: p}, {:name, nil, p}, :namespace), do: true

  defp matches?(%Element{name: name}, test, mode) when mode not in [:attribute, :namespace],
    do: name?(name, test)

  defp matches?(%Attribute{name: name}, test, :attribute), do: name?(name, test)
  defp matches?(_, _, _), do: false

  defp name?(_, :any), do: true
  defp name?(%Name{uri: uri}, {:name, uri, :any}), do: true
  defp name?(%Name{uri: uri, local: local}, {:name, uri, local}), do: true
  defp name?(_, _), do: false
end
