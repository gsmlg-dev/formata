defmodule Formata.XML.Query do
  @moduledoc """
  Reads elements, attributes and text from the XML document tree.

  Passing a document is equivalent to passing its root element. A string
  selector matches a local name with **no namespace**. Use `{uri, local}`
  for a namespaced name, including one in the default namespace. Matching
  uses the namespace URI and ignores the prefix used in the document.
  `{nil, local}` is equivalent to `local`.

  For example, with `<feed xmlns="urn:feed" id="7"><title>Hello</title></feed>`,
  `child_text(doc, {"urn:feed", "title"})` returns `"Hello"`, while
  `attribute(doc, "id")` returns `"7"`. The default namespace applies to
  elements but does not apply to unprefixed attributes.
  """

  alias Formata.XML.{Attribute, CDATA, Comment, Document, Element, Name, ProcessingInstruction}

  @type source :: Document.t() | Element.t()
  @type selector :: String.t() | {String.t() | nil, String.t()}

  @doc "Returns matching direct child elements in document order, or an empty list."
  @spec children(source(), selector()) :: [Element.t()]
  def children(source, selector) do
    {uri, local} = expanded(selector)

    for %Element{name: %Name{uri: ^uri, local: ^local}} = child <- element(source).children,
        do: child
  end

  @doc """
  Returns the attribute value, `""` for an empty value, or `nil` if absent.
  Namespace declarations are kept separately on the element.
  """
  @spec attribute(source(), selector()) :: String.t() | nil
  def attribute(source, selector) do
    {uri, local} = expanded(selector)

    Enum.find_value(element(source).attributes, fn
      %Attribute{name: %Name{uri: ^uri, local: ^local}, value: value} -> value
      _ -> nil
    end)
  end

  @doc """
  Returns the first matching direct child's `text/1`.
  An empty child returns `""` and a missing child returns `nil`.
  """
  @spec child_text(source(), selector()) :: String.t() | nil
  def child_text(source, selector) do
    {uri, local} = expanded(selector)

    Enum.find_value(element(source).children, fn
      %Element{name: %Name{uri: ^uri, local: ^local}} = child -> text(child)
      _ -> nil
    end)
  end

  @doc """
  Concatenates descendant text and CDATA in document order, preserving
  whitespace and ignoring comments and processing instructions.
  """
  @spec text(source()) :: String.t()
  def text(source), do: source |> element() |> content() |> IO.iodata_to_binary()

  defp element(%Document{root: root}), do: root
  defp element(%Element{} = element), do: element

  defp expanded(local) when is_binary(local), do: {nil, local}

  defp expanded({uri, local}) when (is_nil(uri) or is_binary(uri)) and is_binary(local),
    do: {uri, local}

  defp content(%Element{children: children}), do: Enum.map(children, &content/1)
  defp content(%CDATA{value: value}), do: value
  defp content(%Comment{}), do: []
  defp content(%ProcessingInstruction{}), do: []
  defp content(value) when is_binary(value), do: value
end
