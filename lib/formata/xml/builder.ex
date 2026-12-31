defmodule Formata.XML.Builder do
  @moduledoc false

  alias Formata.XML.Document

  # Open elements accumulate children in reverse. The streaming parser can
  # send the same events straight to callers without ever building this tree.
  defstruct [:declaration, :doctype, :root, stack: [], prolog: [], epilog: []]

  def push(state, {:declaration, declaration}), do: %{state | declaration: declaration}
  def push(state, {:doctype, ast}), do: %{state | doctype: ast}
  def push(state, {:start_element, element}), do: %{state | stack: [element | state.stack]}

  def push(%{stack: [node | parents]} = state, {:end_element, _}) do
    element = %{node | children: Enum.reverse(node.children)}

    case parents do
      [] -> %{state | stack: [], root: element}
      _ -> append(%{state | stack: parents}, element)
    end
  end

  def push(state, {_kind, value}), do: append(state, value)

  defp append(%{stack: [parent | rest]} = state, child) do
    parent = %{parent | children: [child | parent.children]}
    %{state | stack: [parent | rest]}
  end

  defp append(%{root: nil} = state, node), do: %{state | prolog: [node | state.prolog]}
  defp append(state, node), do: %{state | epilog: [node | state.epilog]}

  def document(state) do
    %Document{
      root: state.root,
      declaration: state.declaration,
      doctype: state.doctype,
      prolog: Enum.reverse(state.prolog),
      epilog: Enum.reverse(state.epilog)
    }
  end
end
