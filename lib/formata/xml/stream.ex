defmodule Formata.XML.Stream do
  @moduledoc """
  Incremental XML parser for a single UTF-8 document. Uses the same syntax,
  namespace resolution and limits as `Formata.XML.decode/2`. Each feed
  produces complete events in document order. The parser retains open names,
  namespace scopes and one unfinished token, never a tree of completed nodes.
  A text event can span chunks and is emitted when the next markup begins.

      iex> {:ok, parser} = Formata.XML.Stream.new()
      iex> {:ok, [{:start_element, root}], parser} = Formata.XML.Stream.feed(parser, "<p>Hi")
      iex> root.name.local
      "p"
      iex> {:ok, [{:text, "Hi"}, {:end_element, _}], parser} = Formata.XML.Stream.feed(parser, "</p>")
      iex> Formata.XML.Stream.finish(parser)
      {:ok, []}

  A start event has an element with empty children. Empty tags also emit an
  end event. Events are provisional until `finish/1` succeeds. The input may
  be split at any byte, even within a UTF-8 code point or markup delimiter.
  """
  alias Formata.XML.{
    CDATA,
    Comment,
    Declaration,
    Element,
    Limits,
    Name,
    Parser,
    ProcessingInstruction
  }

  @opaque t :: %Parser{}
  @type event ::
          {:declaration, Declaration.t()}
          | {:start_element, Element.t()}
          | {:end_element, Name.t()}
          | {:text, String.t()}
          | {:cdata, CDATA.t()}
          | {:comment, Comment.t()}
          | {:processing_instruction, ProcessingInstruction.t()}

  @doc "Creates an immutable parser state with the options accepted by Formata.XML."
  @spec new(keyword) :: {:ok, t()} | {:error, Formata.XML.errors()}
  def new(opts \\ []) do
    with {:ok, limits} <- Limits.parse(opts), do: {:ok, Parser.new(limits)}
  end

  @doc "Feeds a binary chunk and returns events and the next state."
  @spec feed(t(), binary) :: {:ok, [event()], t()} | {:error, Formata.XML.errors()}
  def feed(%Parser{} = parser, chunk) when is_binary(chunk) do
    with {:ok, state} <- Parser.feed(parser, chunk) do
      {:ok, Enum.reverse(state.sink), %{state | sink: []}}
    end
  end

  @doc "Checks for one complete root and valid trailing content."
  @spec finish(t()) :: {:ok, [event()]} | {:error, Formata.XML.errors()}
  def finish(%Parser{} = parser) do
    with {:ok, state} <- Parser.finish(parser), do: {:ok, Enum.reverse(state.sink)}
  end

  @doc """
  Lazily yields `{:ok, event}` items and a terminal `{:error, errors}` if
  validation fails. No later chunk is read after a failure.
  """
  @spec decode_stream(Enumerable.t(), keyword) :: Enumerable.t()
  def decode_stream(chunks, opts \\ []) do
    Stream.resource(
      fn ->
        with {:ok, parser} <- new(opts) do
          {parser, &Enumerable.reduce(chunks, &1, fn chunk, _ -> {:suspend, chunk} end)}
        end
      end,
      &next/1,
      &halt/1
    )
  end

  defp next(:done), do: {:halt, :done}
  defp next({:error, _} = error), do: {[error], :done}

  defp next({parser, upstream}) do
    case upstream.({:cont, nil}) do
      {:suspended, chunk, continue} when is_binary(chunk) ->
        case feed(parser, chunk) do
          {:ok, events, state} ->
            {Enum.map(events, &{:ok, &1}), {state, continue}}

          {:error, _} = error ->
            continue.({:halt, nil})
            {[error], :done}
        end

      {:suspended, _, continue} ->
        continue.({:halt, nil})

        error =
          Formata.Error.error(:unsupported, :invalid_chunk, "expected a binary XML chunk",
            backend: __MODULE__,
            format: :xml
          )

        {[error], :done}

      {status, _} when status in [:done, :halted] ->
        case finish(parser) do
          {:ok, events} -> {Enum.map(events, &{:ok, &1}), :done}
          {:error, _} = error -> {[error], :done}
        end
    end
  end

  defp halt({%Parser{}, continue}), do: continue.({:halt, nil})
  defp halt(_), do: :ok
end
