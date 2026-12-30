defmodule Formata.Schema.XMLSchema.Wildcard do
  @moduledoc false

  alias Formata.Schema.XMLSchema.{Node, Simple}

  # XML Schema 1.0 Part 1 §3.10. ##other always excludes the absent
  # namespace too. {:other, nil} therefore matches all qualified names.
  @strength %{strict: 2, lax: 1, skip: 0}
  @max_namespaces 65_536

  def compile(node, target) do
    attrs = ~w(namespace processContents)
    Node.allow(node, if(node.tag == "any", do: ~w(minOccurs maxOccurs) ++ attrs, else: attrs))
    Node.empty(node)

    process =
      case Node.option(node, "processContents", ~w(strict lax skip), "strict") do
        "strict" -> :strict
        "lax" -> :lax
        "skip" -> :skip
      end

    %{
      kind: :wildcard,
      namespace: constraint(node.attrs["namespace"] || "##any", target, node),
      process: process,
      path: node.path
    }
  end

  defp constraint("##any", _, _), do: :any
  defp constraint("##other", target, _), do: {:other, target}

  defp constraint(value, target, node) do
    parts = String.split(value, ~r/[\x20\t\r\n]+/, trim: true, parts: @max_namespaces + 1)

    if length(parts) > @max_namespaces,
      do: Node.fail(node, :limit_exceeded, "too many wildcard namespaces")

    {:ok, uri} = Simple.builtin("anyURI")

    MapSet.new(parts, fn
      "##targetNamespace" ->
        target

      "##local" ->
        nil

      "##" <> _ ->
        invalid(node, "invalid wildcard namespace token")

      ns ->
        case Simple.parse(uri, ns) do
          {:ok, _} -> ns
          {:error, :limit_exceeded, message} -> Node.fail(node, :limit_exceeded, message)
          _ -> invalid(node, "invalid wildcard namespace URI")
        end
    end)
  end

  def size(nil), do: 0
  def size(%{namespace: %MapSet{} = set}), do: max(1, MapSet.size(set))
  def size(_), do: 1

  def allows?(nil, _), do: false
  def allows?(%{namespace: :any}, _), do: true
  def allows?(%{namespace: {:other, target}}, {ns, _}), do: ns != nil and ns != target
  def allows?(%{namespace: set}, {ns, _}), do: MapSet.member?(set, ns)

  def restricts?(nil, _), do: true
  def restricts?(_, nil), do: false

  def restricts?(derived, base) do
    @strength[derived.process] >= @strength[base.process] and
      subset?(derived.namespace, base.namespace)
  end

  defp subset?(_, :any), do: true
  defp subset?(same, same), do: true
  defp subset?(%MapSet{} = a, %MapSet{} = b), do: MapSet.subset?(a, b)
  defp subset?(%MapSet{} = set, {:other, ns}), do: nil not in set and ns not in set
  defp subset?(_, _), do: false

  # Attribute wildcard extension takes the derived processContents. Attribute
  # group composition takes the local wildcard's mode, or the first group's.
  def union(nil, derived, _), do: derived
  def union(base, nil, _), do: base

  def union(base, derived, node) do
    %{derived | namespace: combine(base.namespace, derived.namespace, node)}
  end

  defp combine(same, same, _), do: same
  defp combine(:any, _, _), do: :any
  defp combine(_, :any, _), do: :any
  defp combine({:other, _}, {:other, _}, _), do: {:other, nil}
  defp combine(%MapSet{} = a, %MapSet{} = b, _), do: MapSet.union(a, b)
  defp combine(set, {:other, _} = other, node), do: combine(other, set, node)

  defp combine({:other, ns} = other, set, node) do
    cond do
      ns in set and nil in set -> :any
      ns in set -> {:other, nil}
      nil in set -> invalid(node, "attribute wildcard union is not expressible in XSD 1.0")
      true -> other
    end
  end

  def intersect(nil, right, _), do: right
  def intersect(left, nil, _), do: left

  def intersect(left, right, node) do
    %{left | namespace: common(left.namespace, right.namespace, node)}
  end

  defp common(same, same, _), do: same
  defp common(:any, right, _), do: right
  defp common(left, :any, _), do: left
  defp common({:other, nil}, {:other, _} = right, _), do: right
  defp common({:other, _} = left, {:other, nil}, _), do: left

  defp common({:other, _}, {:other, _}, node),
    do: invalid(node, "attribute wildcard intersection is not expressible in XSD 1.0")

  defp common(%MapSet{} = a, %MapSet{} = b, _), do: MapSet.intersection(a, b)
  defp common(set, {:other, _} = other, node), do: common(other, set, node)
  defp common({:other, ns}, set, _), do: set |> MapSet.delete(ns) |> MapSet.delete(nil)

  defp invalid(node, message), do: Node.fail(node, :invalid_schema, message)
end
