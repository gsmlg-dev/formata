defmodule Formata.XML.Stream.Matcher do
  @moduledoc false

  alias Formata.XML.{CDATA, Comment, Element, ProcessingInstruction}
  alias Formata.XML.XPath.{Budget, Evaluator, Index, Values}

  def new(initial, budget) do
    frame = frame(Map.new(initial, &{&1.id, &1}))
    %{stack: [frame], budget: budget, capture: nil, text: [], blocks: [], fragments: 0, size: 0}
  end

  defp frame(steps) do
    Enum.reduce(
      steps,
      %{
        child: %{},
        deep: %{},
        attrs: %{},
        text: false,
        counts: %{},
        element: nil,
        selected: false,
        pending: []
      },
      fn {id, step}, f ->
        f = if step.deep, do: %{f | deep: Map.put(f.deep, id, step)}, else: f

        if step.attr do
          %{f | attrs: Map.put(f.attrs, id, step)}
        else
          %{f | child: Map.put(f.child, id, step), text: f.text or step.test in [:node, :text]}
        end
      end
    )
  end

  def event({:declaration, _}, state), do: {[], state}
  def event({:doctype, _}, state), do: {[], state}
  def event({:text, value}, state), do: characters(state, value, value)
  def event({:cdata, %CDATA{value: value} = node}, state), do: characters(state, node, value)

  def event(event, state) do
    {prefix, state} = flush(state)
    {rows, state} = process(event, state)
    {prefix ++ rows, state}
  end

  defp characters(state, node, value) do
    state = retain(node, state)

    if hd(state.stack).text and value != "" do
      size = state.size + byte_size(value)
      Budget.check(state.budget, :max_string_bytes, size)
      state = %{state | size: size, budget: Budget.charge(state.budget)}

      # A stream can contain millions of tiny adjacent CDATA sections.
      # Compact batches without recopying the whole text prefix.
      if state.fragments == 255 do
        block = IO.iodata_to_binary(Enum.reverse(state.text, [value]))
        {[], %{state | text: [], blocks: [block | state.blocks], fragments: 0}}
      else
        {[], %{state | text: [value | state.text], fragments: state.fragments + 1}}
      end
    else
      {[], state}
    end
  end

  defp flush(%{size: 0} = state), do: {[], state}

  defp flush(state) do
    value = IO.iodata_to_binary(Enum.reverse(state.blocks, Enum.reverse(state.text)))
    leaf(value, %{state | text: [], blocks: [], fragments: 0, size: 0})
  end

  defp process({:start_element, element}, %{stack: [parent | tail]} = state) do
    {selected, steps, parent, budget} = advance(element, parent.child, parent, state.budget)
    # A deep attribute test is carried even across tags with no attributes.
    # Charge for that work independently of the number of attribute visits.
    budget = Budget.charge(budget, map_size(steps))
    child = frame(steps)
    {attributes, child, budget} = attributes(element.attributes, child, budget)
    state = %{state | stack: [child, parent | tail], budget: budget}

    cond do
      state.capture != nil or (selected and Map.get(budget, :result) != :shallow) ->
        state = account(element, %{state | capture: state.capture || {0, 0}})
        child = %{child | selected: selected, element: element, pending: Enum.reverse(attributes)}
        {[], %{state | stack: [child, parent | tail]}}

      selected ->
        {[element | attributes], state}

      true ->
        {attributes, state}
    end
  end

  defp process({:end_element, _}, %{capture: nil, stack: [_ | tail]} = state),
    do: {[], %{state | stack: tail}}

  # Nested matches must follow their ancestor in document order. Retain
  # one shared subtree and an ordered list of references until it closes.
  defp process({:end_element, _}, %{stack: [child, parent | tail]} = state) do
    element = %{child.element | children: Enum.reverse(child.element.children)}
    results = Enum.reverse(child.pending)
    results = if child.selected, do: [element | results], else: results

    if parent.element == nil do
      {List.flatten(results), %{state | stack: [parent | tail], capture: nil}}
    else
      parent = append(parent, element)
      parent = if results == [], do: parent, else: %{parent | pending: [results | parent.pending]}
      {[], %{state | stack: [parent | tail]}}
    end
  end

  defp process({_, node}, state), do: leaf(node, retain(node, state))

  defp retain(_, %{capture: nil} = state), do: state

  defp retain(node, %{stack: [frame | tail]} = state) do
    state = account(node, state)
    %{state | stack: [append(frame, node) | tail]}
  end

  defp append(%{element: e} = f, node), do: %{f | element: %{e | children: [node | e.children]}}

  defp account(node, %{capture: {nodes, bytes}, budget: budget} = state) do
    {count, size} = weight(node)
    Budget.check(budget, :max_match_nodes, nodes + count)
    Budget.check(budget, :max_match_bytes, bytes + size)
    %{state | capture: {nodes + count, bytes + size}}
  end

  defp weight(%Element{name: name, attributes: attrs, namespaces: ns}) do
    n =
      Enum.reduce(attrs, name_size(name), fn a, n ->
        n + name_size(a.name) + byte_size(a.value)
      end)

    size = Enum.reduce(ns, n, fn {p, u}, n -> n + byte_size(p || "") + byte_size(u) end)
    {1 + length(attrs) + map_size(ns), size}
  end

  defp weight(%ProcessingInstruction{target: t, data: d}), do: {1, byte_size(t) + byte_size(d)}
  defp weight(%{value: v}), do: {1, byte_size(v)}
  defp weight(text), do: {1, byte_size(text)}
  defp name_size(n), do: byte_size(n.local) + byte_size(n.prefix || "")

  defp leaf(node, %{stack: [parent | tail]} = state) do
    {yes, _, parent, budget} = advance(node, parent.child, parent, state.budget)
    state = %{state | budget: budget, stack: [parent | tail]}

    cond do
      not yes -> {[], state}
      state.capture == nil -> {[node], state}
      true -> {[], %{state | stack: [%{parent | pending: [node | parent.pending]} | tail]}}
    end
  end

  defp attributes(_, %{attrs: attrs} = f, budget) when map_size(attrs) == 0, do: {[], f, budget}

  defp attributes(attrs, f, budget) do
    {results, f, budget} =
      Enum.reduce(attrs, {[], f, budget}, fn a, {acc, f, b} ->
        {yes, _, f, b} = advance(a, f.attrs, f, b)
        {if(yes, do: [a | acc], else: acc), f, b}
      end)

    {Enum.reverse(results), f, budget}
  end

  defp advance(node, steps, frame, budget) do
    budget = Budget.charge(budget, map_size(steps))

    {selected, next, counts, budget, _} =
      Enum.reduce(steps, {false, frame.deep, frame.counts, budget, nil}, fn
        {_, step}, {yes, next, counts, b, ctx} = acc ->
          if matches?(node, step.test) do
            case predicates(step.filters, node, step.id, counts, b, ctx) do
              {false, counts, b, ctx} ->
                {yes, next, counts, b, ctx}

              {true, counts, b, ctx} when step.next == nil ->
                {true, next, counts, b, ctx}

              {true, counts, b, ctx} ->
                {yes, Map.put(next, step.next.id, step.next), counts, b, ctx}
            end
          else
            acc
          end
      end)

    if selected do
      case node do
        %{value: text} ->
          Budget.check(budget, :max_string_bytes, byte_size(text))

        %ProcessingInstruction{data: text} ->
          Budget.check(budget, :max_string_bytes, byte_size(text))

        _ ->
          :ok
      end
    end

    {selected, next, %{frame | counts: counts}, budget}
  end

  defp matches?(_, :node), do: true
  defp matches?(value, :text), do: is_binary(value)
  defp matches?(%Comment{}, :comment), do: true
  defp matches?(%ProcessingInstruction{}, :processing_instruction), do: true
  defp matches?(%ProcessingInstruction{target: t}, {:processing_instruction, t}), do: true
  defp matches?(%{name: _}, :any), do: true
  defp matches?(%{name: n}, {:name, uri, name}), do: n.uri == uri and name in [:any, n.local]
  defp matches?(_, _), do: false

  defp predicates([], _, _, counts, budget, ctx), do: {true, counts, budget, ctx}

  defp predicates([{expr, index} | rest], node, step, counts, budget, ctx) do
    key = {step, index}
    pos = Map.get(counts, key, 0) + 1
    counts = Map.put(counts, key, pos)
    {ctx, budget} = if ctx, do: {ctx, budget}, else: context(node, budget)
    {value, budget} = Evaluator.eval(expr, %{ctx | position: pos}, budget)

    keep =
      cond do
        is_list(value) -> value != []
        is_number(value) or value in [:nan, :infinity, :negative_infinity] -> value == pos
        true -> Values.boolean(value)
      end

    if keep,
      do: predicates(rest, node, step, counts, budget, ctx),
      else: {false, counts, budget, ctx}
  end

  defp context(%Element{} = element, budget) do
    local = Map.merge(budget, %{scope: nil, max_nodes: length(element.attributes) + 2})
    {index, id, local} = Index.build(element, local)
    {%{index: index, id: id, position: 1, variables: %{}}, %{budget | used: local.used}}
  end

  defp context(leaf, budget) do
    index = {%Index.Entry{node: leaf, first_child: 1, stop: 1}}
    {%{index: index, id: 0, position: 1, variables: %{}}, budget}
  end
end
