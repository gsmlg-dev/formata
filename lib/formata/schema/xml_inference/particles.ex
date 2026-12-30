defmodule Formata.Schema.XMLInference.Particles do
  @moduledoc false

  alias Formata.XML.Element

  # Names have already been checked against the single target namespace.
  # Keep the URI out of map keys as it may be a long inherited binding.
  def key(%{name: name}), do: {name.local, name.uri != nil}

  # Every occurrence supplies type evidence. Occurrence constraints depend
  # on how many distinct parents contain a name and whether any parent
  # repeats it. Adjacent runs suffice to capture all ordering constraints.
  def infer(parents) do
    initial = %{groups: %{}, present: %{}, edges: MapSet.new(), empty?: false}
    model = Enum.reduce(parents, initial, &observe/2)

    case map_size(model.groups) do
      0 -> nil
      _ -> finish(model, length(parents))
    end
  end

  defp observe(element, model) do
    {groups, names, edges, _} =
      Enum.reduce(element.children, {model.groups, MapSet.new(), model.edges, nil}, fn
        %Element{} = child, {groups, names, edges, previous} ->
          name = key(child)
          groups = Map.update(groups, name, [child], &[child | &1])

          edges =
            if previous == nil or previous == name,
              do: edges,
              else: MapSet.put(edges, {previous, name})

          {groups, MapSet.put(names, name), edges, name}

        _, acc ->
          acc
      end)

    present = Enum.reduce(names, model.present, &Map.update(&2, &1, 1, fn n -> n + 1 end))

    %{
      model
      | groups: groups,
        present: present,
        edges: edges,
        empty?: model.empty? or MapSet.size(names) == 0
    }
  end

  defp finish(model, count) do
    names = Map.keys(model.groups)
    repeated? = fn name -> length(model.groups[name]) > model.present[name] end

    {kind, order, attributes} =
      case order(names, model.edges) do
        {:ok, ordered} ->
          {"sequence", ordered, []}

        :cycle ->
          if Enum.any?(names, repeated?) do
            min = if model.empty?, do: "0", else: "1"
            {"choice", Enum.sort(names), [{"minOccurs", min}, {"maxOccurs", "unbounded"}]}
          else
            {"all", Enum.sort(names), []}
          end
      end

    children =
      Enum.map(order, fn name ->
        occurs =
          if kind == "choice" do
            []
          else
            min = if model.present[name] < count, do: "0", else: "1"
            max = if repeated?.(name), do: "unbounded", else: "1"
            [{"minOccurs", min}, {"maxOccurs", max}]
          end

        {name, model.groups[name], occurs}
      end)

    {kind, attributes, children}
  end

  # Kahn's algorithm with lexical tie breaking makes XSD output stable
  # when samples are reordered. A cycle means no sequence can fit all runs.
  defp order(names, edges) do
    outgoing = Enum.group_by(edges, &elem(&1, 0), &elem(&1, 1))
    incoming = Enum.frequencies_by(edges, &elem(&1, 1))
    ready = names |> Enum.reject(&Map.has_key?(incoming, &1)) |> :gb_sets.from_list()
    sort(ready, incoming, outgoing, [])
  end

  defp sort(ready, incoming, outgoing, acc) do
    if :gb_sets.is_empty(ready) do
      if map_size(incoming) == 0, do: {:ok, Enum.reverse(acc)}, else: :cycle
    else
      {name, rest} = :gb_sets.take_smallest(ready)

      {next, counts} =
        Enum.reduce(Map.get(outgoing, name, []), {rest, incoming}, fn child, {queue, counts} ->
          case counts[child] do
            1 -> {:gb_sets.insert(child, queue), Map.delete(counts, child)}
            n -> {queue, Map.put(counts, child, n - 1)}
          end
        end)

      sort(next, counts, outgoing, [name | acc])
    end
  end
end
