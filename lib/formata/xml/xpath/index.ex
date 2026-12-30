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

  alias Formata.XML.XPath.{Budget, Namespace}

  # One entry per occurrence, numbered in document order. When requested,
  # namespace nodes precede attributes, which precede children.
  # The half-open interval [id, stop) covers the entire subtree.
  # Storing a previous sibling index avoids rescanning wide sibling lists.
  defmodule Entry do
    @moduledoc false
    defstruct [:node, :parent, :previous, :first_attribute, :first_child, :stop]
  end

  def build(%Element{} = root, budget) do
    {index, _, budget} = build(%Document{root: root}, budget)
    {index, 1, budget}
  end

  def build(%Document{root: %Element{} = root, prolog: before, epilog: after_root} = doc, budget)
      when is_list(before) and is_list(after_root) do
    budget =
      Map.merge(%{scope: Namespaces.initial(), ids: %{}, id_attributes: MapSet.new()}, budget)

    Budget.check(budget, :max_nodes, 1)
    {prolog, prev, next, budget} = sequence(before, :misc, 0, nil, 1, budget, [])
    {tree, stop, budget} = visit(root, 0, prev, next, budget)
    {epilog, _, stop, budget} = sequence(after_root, :misc, 0, next, stop, budget, [])
    first = %Entry{node: doc, first_child: 1, stop: stop}
    {List.to_tuple(List.flatten([first, prolog, tree, epilog])), 0, budget}
  end

  def build(_, _), do: invalid()

  def node_at(index, id), do: elem(index, id).node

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
    {attributes, _, first, budget} = sequence(attrs, :attributes, id, nil, start, budget, [])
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
      case Namespaces.resolve("r", declarations, budget.scope) do
        {:ok, _, _, _, scope} -> scope
        _ -> invalid()
      end

    start = id + 1 + map_size(scope)
    Budget.check(budget, :max_nodes, start)

    bindings =
      scope
      |> Enum.sort()
      |> Enum.with_index(id + 1)
      |> Enum.map(fn {{prefix, uri}, slot} ->
        node = %Namespace{prefix: prefix || "", uri: uri}
        %Entry{node: node, parent: id, first_child: slot + 1, stop: slot + 1}
      end)

    {bindings, start, %{budget | scope: scope}}
  end

  defp namespaces(_, _, _), do: invalid()

  defp sequence([], _, _, prev, id, budget, acc), do: {Enum.reverse(acc), prev, id, budget}

  defp sequence([node | rest], kind, parent, prev, id, budget, acc)
       when kind == :children and (is_binary(node) or is_struct(node, CDATA)) do
    {text, tail, budget} = text_run([node | rest], [], 0, budget)

    if text == "" do
      sequence(tail, kind, parent, prev, id, budget, acc)
    else
      leaf(text, tail, kind, parent, prev, id, budget, acc)
    end
  end

  defp sequence([%Element{} = node | rest], :children, parent, prev, id, budget, acc) do
    {tree, stop, budget} = visit(node, parent, prev, id, budget)
    sequence(rest, :children, parent, id, stop, budget, [tree | acc])
  end

  defp sequence([node | rest], kind, parent, prev, id, budget, acc) do
    case {kind, node} do
      {:attributes, %Attribute{name: %Name{} = name, value: value}} ->
        validate_name(name)
        validate_text(value)

      {k, %Comment{value: value}} when k != :attributes ->
        validate_text(value)

      {k, %ProcessingInstruction{target: target, data: data}} when k != :attributes ->
        validate_text(target)
        validate_text(data)

      _ ->
        invalid()
    end

    budget = register_id(node, parent, budget)
    leaf(node, rest, kind, parent, prev, id, budget, acc)
  end

  defp sequence(_, _, _, _, _, _, _), do: invalid()

  @xml_id {"http://www.w3.org/XML/1998/namespace", "id"}
  defp register_id(%Attribute{name: name, value: value}, parent, budget) do
    key = {name.uri, name.local}

    if key == @xml_id or MapSet.member?(budget.id_attributes, key) do
      value = trim_xml_space(value)
      valid = if key == @xml_id, do: Syntax.valid_ncname?(value), else: Syntax.valid_name?(value)
      if valid, do: %{budget | ids: Map.put_new(budget.ids, value, parent)}, else: budget
    else
      budget
    end
  end

  defp register_id(_, _, budget), do: budget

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
    case node_at(index, id) do
      text when is_binary(text) ->
        size = bytes + byte_size(text)
        Budget.check(budget, :max_string_bytes, size)
        collect_text(index, id + 1, stop, [text | acc], size, budget)

      _ ->
        collect_text(index, id + 1, stop, acc, bytes, budget)
    end
  end

  def language(_, nil, budget), do: {nil, budget}

  def language(index, id, budget) do
    entry = elem(index, id)
    budget = Budget.charge(budget, entry.first_child - id)

    case find_lang(index, id + 1, entry.first_child) do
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
  def select(index, id, axis, test, budget) do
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
        scan(index, id + 1, entry.first_attribute, :namespace, test, budget, [])

      :attribute when is_struct(entry.node, Element) ->
        scan(index, entry.first_attribute, entry.first_child, :attribute, test, budget, [])

      axis when axis in [:attribute, :namespace] ->
        {[], budget}

      :child ->
        scan(index, entry.first_child, entry.stop, :child, test, budget, [])

      :descendant ->
        scan(index, entry.first_child, entry.stop, :forward, test, budget, [])

      :descendant_or_self ->
        first = if matches?(entry.node, test, :element), do: [id], else: []
        scan(index, entry.first_child, entry.stop, :forward, test, budget, first)

      :following ->
        scan(index, entry.stop, tuple_size(index), :forward, test, budget, [])

      :preceding ->
        scan(index, id - 1, -1, {:preceding, id}, test, budget, [])

      :ancestor ->
        scan(index, entry.parent, nil, :ancestor, test, budget, [])

      :ancestor_or_self ->
        scan(index, id, nil, :ancestor, test, budget, [])

      _
      when is_nil(entry.parent) or is_struct(entry.node, Attribute) or
             is_struct(entry.node, Namespace) ->
        {[], budget}

      :preceding_sibling ->
        scan(index, entry.previous, nil, :previous, test, budget, [])

      :following_sibling ->
        scan(index, entry.stop, elem(index, entry.parent).stop, :child, test, budget, [])
    end
  end

  defp one(node, id, test, budget) do
    if matches?(node, test, :element), do: {[id], budget}, else: {[], budget}
  end

  defp scan(_, stop, stop, _, _, budget, acc), do: {Enum.reverse(acc), budget}

  defp scan(index, id, stop, mode, test, budget, acc) do
    entry = elem(index, id)

    next =
      case mode do
        :child -> entry.stop
        :ancestor -> entry.parent
        :previous -> entry.previous
        {:preceding, _} -> id - 1
        _ -> id + 1
      end

    include =
      case mode do
        :forward ->
          not is_struct(entry.node, Attribute) and not is_struct(entry.node, Namespace)

        {:preceding, start} ->
          entry.stop <= start and not is_struct(entry.node, Attribute) and
            not is_struct(entry.node, Namespace)

        _ ->
          true
      end

    acc = if include and matches?(entry.node, test, mode), do: [id | acc], else: acc
    scan(index, next, stop, mode, test, Budget.charge(budget), acc)
  end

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
