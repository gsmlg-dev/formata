defmodule Formata.XML.XPath.ForestTest do
  use ExUnit.Case, async: true

  alias Formata.XML
  alias Formata.XML.XPath.{Budget, Index}

  @axes ~w(self child parent ancestor ancestor_or_self descendant descendant_or_self
           preceding following preceding_sibling following_sibling namespace attribute)a

  test "every axis and link stays local, even between identical documents" do
    {:ok, doc} =
      XML.decode("""
      <?before x?><r xmlns:p="urn:p" xml:lang="en">
        <p:a xml:id="x">first</p:a><!--comment--><b n="1">last</b>
      </r><?after x?>
      """)

    budget = Budget.new(%{max_nodes: 100, max_string_bytes: 100, max_operations: 100})
    {index, 0, %{ids: ids}} = Index.build(doc, budget)
    original = Index.forest(index, ids)
    {forest, second} = Index.append(original, index, ids)
    {forest, third} = Index.append(forest, index, ids)

    assert Index.current(%{index: original}, %{index: forest}) == forest
    assert Index.current(%{index: index}, budget) == index
    assert tuple_size(index) <= second
    assert second + tuple_size(index) <= third

    for root <- [0, second, third], local <- 0..(tuple_size(index) - 1) do
      id = root + local
      assert Index.root(id) == root
      assert Index.ids(forest, id) == %{"x" => root + ids["x"]}
      assert Index.node_at(forest, id) == Index.node_at(index, local)
      assert Index.string(forest, id, budget) == Index.string(index, local, budget)
      assert Index.language(forest, id, budget) == Index.language(index, local, budget)
      assert Index.subtree_end(forest, id) == root + Index.subtree_end(index, local)
      assert Index.parent(forest, id) == rebase(Index.parent(index, local), root)
      assert Index.previous(forest, id) == rebase(Index.previous(index, local), root)

      for axis <- @axes, take <- [:all, :first] do
        {expected, spent} = Index.select(index, local, axis, :node, budget, take)

        assert Index.select(forest, id, axis, :node, budget, take) ==
                 {Enum.map(expected, &(&1 + root)), spent}
      end
    end
  end

  defp rebase(nil, _), do: nil
  defp rebase(id, root), do: id + root
end
