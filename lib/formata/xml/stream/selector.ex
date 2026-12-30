defmodule Formata.XML.Stream.Selector do
  @moduledoc false

  alias Formata.{Codec, Error}
  alias Formata.XML.XPath
  alias Formata.XML.Stream, as: XMLStream
  alias Formata.XML.Stream.Matcher
  alias Formata.XML.XPath.Budget

  @enforce_keys [:initial]
  defstruct [:initial]
  @opaque t :: %__MODULE__{initial: list()}

  @defaults %{
    max_operations: 2_000_000,
    max_string_bytes: 16_777_216,
    max_match_bytes: 16_777_216,
    max_match_nodes: 100_000
  }

  @fields [backend: XMLStream, format: :xml]
  @anywhere {:descendant_or_self, :node, []}
  @batch 8192

  def compile(expression, opts) when is_binary(expression) and is_list(opts) do
    with {:ok, query} <- XPath.compile(expression, opts), do: compile(query, [])
  end

  def compile(%XPath{expression: ast}, []) do
    {paths, _} = paths(ast, 0, [])
    {:ok, %__MODULE__{initial: paths}}
  catch
    :not_streamable ->
      Error.error(
        :unsupported,
        :not_streamable,
        "XPath requires unsupported streaming context",
        @fields
      )
  end

  def compile(_, _), do: invalid()

  def stream(binary, expression, opts) when is_binary(binary),
    do: stream([binary], expression, opts)

  def stream(chunks, expression, opts) do
    with true <- Keyword.keyword?(opts) and length(opts) == map_size(Map.new(opts)),
         {compiler, opts} <- Keyword.split(opts, [:namespaces]),
         {:ok, plan} <- plan(expression, compiler),
         {runtime, xml} <- Keyword.split(opts, [:result | Map.keys(@defaults)]),
         :ok <- options(runtime),
         :ok <- enumerable(chunks) do
      limits = Map.merge(@defaults, Map.new(runtime))
      initial = Matcher.new(plan.initial, Budget.new(limits))
      xml = Keyword.put_new(xml, :max_token_bytes, 16_777_216)

      chunks
      |> Stream.flat_map(&batches/1)
      |> XMLStream.decode_stream(xml)
      |> Stream.transform(initial, &consume/2)
      |> Stream.take_while(&(&1 != :stop))
    else
      false -> [invalid()]
      {:error, _} = error -> [error]
    end
  end

  defp plan(%__MODULE__{} = plan, []), do: {:ok, plan}
  defp plan(expression, opts), do: compile(expression, opts)

  defp enumerable(chunks) do
    if Enumerable.impl_for(chunks) != nil and (not is_function(chunks) or is_function(chunks, 2)),
      do: :ok,
      else:
        Error.error(
          :unsupported,
          :invalid_chunk,
          "expected an enumerable of binary XML chunks",
          @fields
        )
  end

  defp options(opts) do
    limits =
      for key <- Map.keys(@defaults),
          do: {key, &(is_integer(&1) and &1 > 0), "a positive integer"}

    Codec.check_options(
      opts,
      [{:result, &(&1 in [:subtree, :shallow]), ":subtree or :shallow"} | limits],
      @fields
    )
  end

  defp invalid,
    do:
      Error.error(
        :unsupported,
        :invalid_option,
        "expected an XPath query and unique streaming options",
        @fields
      )

  # Limit the event list produced by a single parser feed, even when the
  # caller provides the whole input as one chunk. Never build a list of slices.
  defp batches(input) when is_binary(input) and byte_size(input) > @batch do
    Stream.unfold(input, fn
      "" -> nil
      <<part::binary-size(@batch), rest::binary>> -> {part, rest}
      last -> {last, ""}
    end)
  end

  defp batches(input), do: [input]

  defp consume({:error, _} = error, _), do: {[error, :stop], nil}

  defp consume({:ok, event}, state) do
    {items, state} = Matcher.event(event, state)
    {Enum.map(items, &{:ok, &1}), state}
  catch
    {:xpath_error, code, message, details} ->
      error = Error.error(:transform, code, message, [details: details] ++ @fields)
      {[error, :stop], nil}
  end

  # Each path is a chain. Carry the next tests down open ancestors, using
  # step IDs to merge overlapping descendant contexts without losing the
  # per-parent position counters required by //item[1].
  defp paths({:binary, "|", left, right}, id, acc) do
    {acc, id} = paths(right, id, acc)
    paths(left, id, acc)
  end

  defp paths({:path, base, [_ | _] = steps}, id, acc) when base in [:root, :context] do
    {step, id} = chain(steps, id, false)
    {[step | acc], id}
  end

  defp paths(_, _, _), do: throw(:not_streamable)

  defp chain([@anywhere | tail], id, _), do: chain(tail, id, true)
  defp chain([{:self, :node, []} | tail], id, deep), do: chain(tail, id, deep)

  defp chain([{axis, test, predicates} | tail], id, deep)
       when axis in [:child, :attribute, :descendant] do
    attr = axis == :attribute
    if attr and tail != [], do: throw(:not_streamable)
    if axis == :descendant and predicates != [], do: throw(:not_streamable)

    element = not attr and (test in [:node, :any] or match?({:name, _, _}, test))
    Enum.each(predicates, &check(&1, element))
    {next, last} = if tail == [], do: {nil, id + 1}, else: chain(tail, id + 1, false)

    {%{
       id: id,
       deep: deep or axis == :descendant,
       attr: attr,
       test: test,
       filters: Enum.with_index(predicates),
       next: next
     }, last}
  end

  defp chain(_, _, _), do: throw(:not_streamable)

  # Only context already known at the candidate event is available.
  # Full XPath arithmetic, comparisons and string conversions are delegated
  # to the existing evaluator using a one-node context with its attributes.
  defp check({:path, :context, [{:attribute, _, []}]}, _), do: :ok
  defp check({:path, :context, [{:self, :node, []}]}, false), do: :ok
  defp check({:call, name, _}, _) when name in ["last", "id", "lang"], do: throw(:not_streamable)

  defp check({:call, name, []}, true)
       when name in ["number", "string", "normalize-space", "string-length"],
       do: throw(:not_streamable)

  defp check({:call, _, args}, element), do: Enum.each(args, &check(&1, element))
  defp check({:negate, arg}, element), do: check(arg, element)

  defp check({:binary, _, a, b}, element) do
    check(a, element)
    check(b, element)
  end

  defp check(value, _) when is_number(value) or is_binary(value) or is_atom(value), do: :ok
  defp check(_, _), do: throw(:not_streamable)
end
