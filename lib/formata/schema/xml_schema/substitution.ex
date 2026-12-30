defmodule Formata.Schema.XMLSchema.Substitution do
  @moduledoc false

  alias Formata.Schema.XMLSchema.{Compiler, Derivation, Node}

  # XSD 1.0 §3.3.6. Affiliation constraints apply even to unused
  # declarations. Blocking is per particle head and does not remove
  # an intermediate affiliation from the transitive graph.
  def groups(cache, budget) do
    Enum.reduce(cache, {%{}, budget}, fn
      {{:element, _}, %{head: name} = member}, acc when not is_nil(name) ->
        head = Map.fetch!(cache, {:element, name})
        type = Compiler.resolve(member.type, cache)
        base = Compiler.resolve(head.type, cache)

        unless Derivation.compatible?(type, base, head.final),
          do:
            Node.fail(
              member,
              :invalid_derivation,
              "substitution type is not permitted by its head",
              %{head: name}
            )

        if member.abstract, do: acc, else: link(member, type, head, cache, acc)

      _, acc ->
        acc
    end)
  end

  defp link(member, _, _, _, {_, 0}),
    do:
      Node.fail(member, :limit_exceeded, "XSD max_components exceeded", %{limit: :max_components})

  defp link(member, type, head, cache, {groups, budget}) do
    base = Compiler.resolve(head.type, cache)

    groups =
      if "substitution" not in head.block and
           Derivation.substitutable?(type, base, head.block, cache) do
        members = Map.get(groups, head.name, %{})
        Map.put(groups, head.name, Map.put(members, member.name, member.identity))
      else
        groups
      end

    acc = {groups, budget - 1}

    if head.head,
      do: link(member, type, Map.fetch!(cache, {:element, head.head}), cache, acc),
      else: acc
  end
end
