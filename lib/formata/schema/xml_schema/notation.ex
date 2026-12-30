defmodule Formata.Schema.XMLSchema.Notation do
  @moduledoc false

  alias Formata.Schema.XMLSchema.{Node, Simple}

  # Notation identifiers describe an external format. A system URI is
  # validated as data and must never be passed to the schema resolver.
  def compile(node) do
    Node.allow(node, ~w(name public system))

    case Node.children(node) do
      [] -> :ok
      [child | _] -> Node.fail(child, :invalid_schema, "notation permits only one annotation")
    end

    unless Map.has_key?(node.attrs, "public") or Map.has_key?(node.attrs, "system"),
      do: Node.fail(node, :invalid_schema, "notation requires a public or system identifier")

    %{
      name: {node.context.target, Node.name(node)},
      public: identifier(node, "public", "token"),
      system: identifier(node, "system", "anyURI"),
      path: node.path
    }
  end

  defp identifier(node, attr, type) do
    if text = node.attrs[attr] do
      {:ok, simple} = Simple.builtin(type)

      case Simple.parse(simple, text) do
        {:ok, {:uri, uri}} -> uri
        {:ok, token} -> token
        {:error, :limit_exceeded, message} -> Node.fail(node, :limit_exceeded, message)
        _ -> Node.fail(node, :invalid_schema, "invalid notation #{attr} identifier")
      end
    end
  end
end
