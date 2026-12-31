defmodule Formata.XML.Stream do
  @moduledoc """
  Incremental XML parser for one document. Uses the same encodings, syntax,
  namespace resolution and limits as `Formata.XML.decode/2`. Each feed
  produces complete events in document order. The parser retains open names,
  namespace scopes and one unfinished token, never a tree of completed nodes.
  With `dtd: :internal` it also retains the declaration tables and emits one
  `{:doctype, ast}` event. Entity references produce ordinary content events.
  A text event can span chunks and is emitted when the next markup begins.

      iex> {:ok, parser} = Formata.XML.Stream.new()
      iex> {:ok, [{:start_element, root}], parser} = Formata.XML.Stream.feed(parser, "<p>Hi")
      iex> root.name.local
      "p"
      iex> {:ok, [{:text, "Hi"}, {:end_element, _}], parser} = Formata.XML.Stream.feed(parser, "</p>")
      iex> Formata.XML.Stream.finish(parser)
      {:ok, []}

  For a lazy stream of matching nodes use `xpath/3`. Use `compile_xpath/2`
  to check the streaming subset before opening a source.

      iex> alias Formata.XML.Stream, as: XMLStream
      iex> {:ok, query} = XMLStream.compile_xpath("//i[@active='yes']/text()")
      iex> chunks = ["<r><i active='yes'>fir", "st</i><i>next</i></r>"]
      iex> Enum.to_list(XMLStream.xpath(chunks, query))
      [{:ok, "first"}]

  A start event has an element with empty children. Empty tags also emit an
  end event. Events are provisional until `finish/1` succeeds. The input may
  be split at any byte, even within a BOM, character or surrogate pair.
  The document limit counts original bytes, including the BOM. Token limits
  count UTF-8 bytes before line-end normalization and reference expansion.
  """
  alias Formata.XML.Stream.Selector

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
          | {:doctype, Formata.XML.DTD.AST.t()}
          | {:start_element, Element.t()}
          | {:end_element, Name.t()}
          | {:text, String.t()}
          | {:cdata, CDATA.t()}
          | {:comment, Comment.t()}
          | {:processing_instruction, ProcessingInstruction.t()}

  @typedoc "Reusable, immutable streaming XPath plan."
  @opaque query :: Selector.t()

  @doc """
  Checks a path for one-pass evaluation. String expressions take the
  same options as `Formata.XML.XPath.compile/2`. A previously compiled
  `Formata.XML.XPath` already has its namespace bindings.

  Supports forward element paths with `/`, `//`, name tests, wildcards,
  attribute and position predicates, and terminal attribute, text,
  comment and processing-instruction selections. Unsupported expressions
  produce `:not_streamable` without reading input.
  """
  @spec compile_xpath(binary | Formata.XML.XPath.t(), keyword) ::
          {:ok, query} | {:error, Formata.XML.errors()}
  defdelegate compile_xpath(expression, opts \\ []), to: Selector, as: :compile

  @doc """
  Lazily selects XPath nodes from XML bytes or binary chunks.
  Each item is `{:ok, node}` or a terminal `{:error, errors}`. Matches are
  provisional until the stream finishes. Early termination closes the
  producer and leaves the rest of the input unchecked.

  Element results include children by default. Use `result: :shallow`
  for start tags with empty children. Only declarations local to each
  element are retained, as in `Formata.XML.xpath/3`. Terminal attributes
  are structs. Text merges adjacent text and CDATA.

  String paths accept `:namespaces`. XML input limits apply to the entire
  document. Additional limits are `:max_operations` (2,000,000),
  `:max_token_bytes` (16 MiB), `:max_string_bytes` (16 MiB),
  `:max_match_nodes` (100,000) and `:max_match_bytes` (16 MiB).
  The last two bound each outermost captured subtree. See the XML
  streaming guide for exact scope and large input settings.
  """
  @spec xpath(Enumerable.t() | binary, binary | Formata.XML.XPath.t() | query, keyword) ::
          Enumerable.t()
  defdelegate xpath(chunks, expression, opts \\ []), to: Selector, as: :stream

  @doc """
  Creates an immutable parser state with the options accepted by Formata.XML.
  Optionally bound the size of each token in UTF-8 bytes with `:max_token_bytes`.
  """
  @spec new(keyword) :: {:ok, t()} | {:error, Formata.XML.errors()}
  def new(opts \\ []) do
    with {:ok, limits} <- limits(opts), do: {:ok, Parser.new(limits)}
  end

  defp limits(opts) when is_list(opts) do
    if Keyword.keyword?(opts) and Keyword.has_key?(opts, :max_token_bytes) do
      {tokens, xml} = Keyword.split(opts, [:max_token_bytes])

      with :ok <- Limits.unique_options(tokens),
           :ok <-
             Formata.Codec.check_options(
               tokens,
               [{:max_token_bytes, &(is_integer(&1) and &1 > 0), "a positive integer"}],
               backend: __MODULE__,
               format: :xml
             ),
           {:ok, limits} <- Limits.parse(xml) do
        {:ok, Map.merge(limits, Map.new(tokens))}
      end
    else
      Limits.parse(opts)
    end
  end

  defp limits(_),
    do:
      Formata.Error.error(:unsupported, :invalid_option, "expected XML stream options",
        backend: __MODULE__,
        format: :xml
      )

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
