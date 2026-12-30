defmodule Formata.Schema.XMLSchema.Redefine do
  @moduledoc false

  alias Formata.Schema.XMLSchema.{Derivation, Node}
  alias Formata.Schema.XMLSchema.Simple.Numbers

  @kinds %{
    "simpleType" => :type,
    "complexType" => :type,
    "group" => :group,
    "attributeGroup" => :attribute_group
  }

  def children(node) do
    Enum.flat_map(Node.children(node), fn
      %{tag: "annotation"} = ann ->
        Node.annotation(ann)
        []

      %{tag: tag} = item when is_map_key(@kinds, tag) ->
        [item]

      item ->
        Node.unsupported(item)
    end)
  end

  # Only the base or single self-reference in a redefinition can see the
  # original. Its internal name cannot be expressed by any XML QName.
  def name(%{private_name: key}, _), do: key
  def name(node, target), do: {target, Node.name(node)}

  def reference(%{path: path, context: %{redirect: {path, key, old}}}, key), do: old
  def reference(_, key), do: key

  def prepare(defs, [], _), do: defs

  def prepare(defs, changes, links) do
    # A document may itself have been redefined. Apply changes in document
    # postorder, assigning an immutable name to each superseded version.
    keys = for {_, items} <- changes, item <- items, into: MapSet.new(), do: slot(item)

    {originals, others} =
      Enum.split_with(defs, &(Map.has_key?(@kinds, &1.tag) and MapSet.member?(keys, slot(&1))))

    slots =
      Enum.reduce(originals, %{}, fn node, slots ->
        key = slot(node)
        if Map.has_key?(slots, key), do: invalid(node, "ambiguous original definition")
        Map.put(slots, key, node)
      end)

    targets = Enum.uniq_by(changes, &elem(&1, 0))

    visible =
      Map.new(targets, fn {source, _} -> {source, closure(source, links, MapSet.new())} end)

    {slots, hidden, _} =
      Enum.reduce(changes, {slots, [], 0}, fn {source, items}, acc ->
        Enum.reduce(items, acc, &replace(&1, visible[source], &2))
      end)

    # Process superseded definitions as well as replacements, even if
    # no element refers to them. Invalid bases must fail compilation.
    Enum.reverse(hidden, Map.values(slots) ++ others)
  end

  defp slot(node), do: {node.tag, name(node, node.context.target)}

  defp closure(source, links, visited) do
    if MapSet.member?(visited, source) do
      visited
    else
      Enum.reduce(
        Map.get(links, source, []),
        MapSet.put(visited, source),
        &closure(&1, links, &2)
      )
    end
  end

  defp replace(node, visible, {slots, hidden, version}) do
    {tag, {namespace, local} = public} = slot(node)
    original = slots[{tag, public}]

    unless original && original.context.source != node.context.source &&
             MapSet.member?(visible, original.context.source),
           do: invalid(node, "no unique definition of #{local} in redefined schema")

    kind = Map.fetch!(@kinds, tag)
    private = {namespace, {:redefined, version, local}}
    previous = Map.put(original, :private_name, private)
    key = {kind, private}

    replacement =
      case redirect(node, public) do
        nil ->
          Map.put(node, :restricts, key)

        path ->
          ctx = Map.put(node.context, :redirect, {path, {kind, public}, key})
          %{node | context: ctx}
      end

    {Map.put(slots, {tag, public}, replacement), [previous | hidden], version + 1}
  end

  defp redirect(%{tag: tag} = node, public) when tag in ["simpleType", "complexType"] do
    steps =
      case {tag, Node.children(node)} do
        {"simpleType", [%{tag: "restriction"} = step]} ->
          [step]

        {"complexType", [%{tag: content} = child]}
        when content in ["complexContent", "simpleContent"] ->
          Node.children(child)

        _ ->
          []
      end

    case steps do
      [%{tag: method} = step] when method in ["restriction", "extension"] ->
        if Node.qname(step, Node.get!(step, "base")) != public,
          do: invalid(step, "redefined type must derive from its own name")

        step.path

      _ ->
        invalid(node, "missing derivation in redefined type")
    end
  end

  defp redirect(node, public) do
    case self_references(node, node.tag, public, []) do
      [] ->
        nil

      [ref] ->
        if node.tag == "group" do
          for attr <- ["minOccurs", "maxOccurs"] do
            unless Numbers.decimal(ref.attrs[attr] || "1", true) == {:ok, {:decimal, 1, "1", ""}},
              do: invalid(ref, "redefined group self-reference must occur exactly once")
          end
        end

        ref.path

      _ ->
        invalid(node, "multiple self-references in a redefined group")
    end
  end

  defp self_references(node, tag, public, acc) do
    Enum.reduce(Node.children(node), acc, fn
      %{tag: ^tag, attrs: %{"ref" => name}} = ref, acc ->
        if Node.qname(ref, name) == public, do: [ref | acc], else: acc

      %{tag: "annotation"}, acc ->
        acc

      child, acc ->
        self_references(child, tag, public, acc)
    end)
  end

  # A group without a self-reference is a restriction (XSD 1.0 §4.2.2).
  # Check all versions after forward element and attribute references resolve.
  def check(items, cache) do
    Enum.each(items, fn
      %{restricts: {kind, _} = key} = node ->
        current = Map.fetch!(cache, {kind, name(node, node.context.target)})
        original = Map.fetch!(cache, key)
        check_group(kind, node, current, original, cache)

      _ ->
        :ok
    end)
  end

  defp check_group(:attribute_group, node, current, original, cache) do
    for {name, attr} <- original.attrs,
        attr.use == "required",
        not Map.has_key?(current.attrs, name),
        do: invalid(node, "redefined group drops a required attribute")

    Derivation.check(node, content(current), content(original), cache)
  end

  defp check_group(:group, node, current, original, cache) do
    Derivation.check(node, content(%{model: current}), content(%{model: original}), cache)
  end

  defp content(parts),
    do:
      Map.merge(
        %{kind: :complex, attrs: %{}, wildcard: nil, model: nil, mixed: false, simple: nil},
        parts
      )

  defp invalid(node, message), do: Node.fail(node, :invalid_schema, message)
end
