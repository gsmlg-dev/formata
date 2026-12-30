defmodule Formata.XML.Parser do
  @moduledoc false

  alias Formata.Error

  alias Formata.XML.{
    Builder,
    CDATA,
    Comment,
    Element,
    Lexer,
    Markup,
    Namespaces,
    References,
    Syntax
  }

  # offset, line and column are the start of the pending token, before XML
  # normalization. The lexer holds a constant-sized delimiter state.
  defstruct [
    :limits,
    :sink,
    phase: :start,
    stack: [],
    depth: 0,
    nodes: 0,
    mode: :idle,
    pieces: [],
    blocks: [],
    count: 0,
    bytes: 0,
    offset: 0,
    line: 1,
    column: 1
  ]

  def new(limits), do: %__MODULE__{limits: limits, sink: []}

  def decode(input, limits) do
    state = %__MODULE__{limits: limits, sink: %Builder{}}

    with {:ok, state} <- feed(state, input),
         {:ok, state} <- finish(state) do
      {:ok, Builder.document(state.sink)}
    end
  end

  def feed(state, chunk) do
    bytes = state.bytes + byte_size(chunk)
    check_limit(state, :max_bytes, bytes)
    {:ok, scan(%{state | bytes: bytes}, chunk)}
  catch
    {__MODULE__, error} -> {:error, [error]}
  end

  def finish(state) do
    state =
      case state.mode do
        :idle ->
          state

        :text ->
          token(state, :text, "")

        _ ->
          pending = combine(state, "")
          validate(state, pending)
          fail_at(state, pending, byte_size(pending), :incomplete, "unfinished XML markup")
      end

    case state.phase do
      :after_root -> {:ok, state}
      :content -> fail(state, :incomplete, "missing XML end tag")
      _ -> fail(state, :incomplete, "expected one XML root element")
    end
  catch
    {__MODULE__, error} -> {:error, [error]}
  end

  defp scan(state, ""), do: state

  defp scan(state, data) do
    case Lexer.next(data, state.mode) do
      {:more, mode} ->
        check_token(state, 0)
        buffer(%{state | mode: mode}, data)

      {:token, kind, rest} ->
        check_token(state, byte_size(rest))
        size = byte_size(data) - byte_size(rest)
        part = binary_part(data, 0, size)
        scan(token(state, kind, part), rest)

      {:error, code, message, remaining} ->
        check_token(state, remaining)
        # The first byte of a bad delimiter can be in an earlier chunk.
        raw = combine(state, data)
        fail_at(state, raw, byte_size(raw) - remaining, code, message)
    end
  end

  # Count both the fragments on previous feeds and this token's slice.
  # The document decoder does not set a separate streaming token limit.
  defp check_token(%{limits: %{max_token_bytes: _}} = state, rest),
    do: check_limit(state, :max_token_bytes, state.bytes - state.offset - rest)

  defp check_token(_, _), do: :ok

  # Batch small fragments to avoid both repeated prefix concatenation and
  # retaining one list cell per byte when a long token arrives byte by byte.
  defp buffer(%{count: 255} = state, chunk) do
    block = IO.iodata_to_binary(Enum.reverse(state.pieces, [chunk]))
    %{state | blocks: [block | state.blocks], pieces: [], count: 0}
  end

  defp buffer(state, chunk) do
    %{state | pieces: [:binary.copy(chunk) | state.pieces], count: state.count + 1}
  end

  defp combine(%{pieces: [], blocks: [], sink: %Builder{}}, part), do: part
  defp combine(%{pieces: [], blocks: []}, part), do: :binary.copy(part)

  defp combine(state, part) do
    IO.iodata_to_binary(Enum.reverse(state.blocks, Enum.reverse(state.pieces, [part])))
  end

  defp token(state, kind, part) do
    raw = combine(state, part)
    state = %{state | mode: :idle, pieces: [], blocks: [], count: 0}
    {state, raw} = strip_bom(state, raw)
    {line, column} = validate(state, raw)
    next = accept(state, kind, raw)
    %{next | offset: state.offset + byte_size(raw), line: line, column: column}
  end

  defp strip_bom(%{offset: 0} = state, <<0xEF, 0xBB, 0xBF, rest::binary>>),
    do: {%{state | offset: 3}, rest}

  defp strip_bom(state, raw), do: {state, raw}

  defp accept(state, :text, ""), do: state

  defp accept(%{phase: :content} = state, :text, raw) do
    state = charge(state)

    case References.decode(raw, :text) do
      {:ok, value} -> emit(state, {:text, value})
      {:error, code, message, offset} -> fail_at(state, raw, offset, code, message)
    end
  end

  defp accept(state, :text, raw) do
    case skip_space(raw) do
      "" ->
        misc(state)

      rest ->
        fail_at(
          state,
          raw,
          byte_size(raw) - byte_size(rest),
          :syntax,
          "unexpected character data outside the XML root"
        )
    end
  end

  defp accept(state, :comment, raw) do
    value = binary_part(raw, 4, byte_size(raw) - 7)
    emit(charge(misc(state)), {:comment, %Comment{value: Markup.normalize_lines(value)}})
  end

  defp accept(%{phase: :content} = state, :cdata, raw) do
    value = binary_part(raw, 9, byte_size(raw) - 12)
    emit(charge(state), {:cdata, %CDATA{value: Markup.normalize_lines(value)}})
  end

  defp accept(state, :cdata, _), do: fail(state, :syntax, "CDATA outside the XML root")

  defp accept(state, :markup, raw) do
    case Markup.parse(raw, state.limits.max_attributes) do
      {:start, tag, attrs, empty} ->
        open(state, tag, attrs, empty)

      {:end, tag} ->
        close(state, tag)

      {:pi, node} ->
        emit(charge(misc(state)), {:processing_instruction, node})

      {:declaration, decl} when state.phase == :start ->
        emit(%{state | phase: :prolog}, {:declaration, decl})

      {:declaration, _} ->
        fail(state, :syntax, "XML declaration must be first")

      {:error, :limit_exceeded, message, offset} ->
        fail_at(state, raw, offset, :limit_exceeded, message, %{
          limit: :max_attributes,
          max: state.limits.max_attributes,
          actual: state.limits.max_attributes + 1
        })

      {:error, code, message, offset} ->
        fail_at(state, raw, offset, code, message)
    end
  end

  defp misc(%{phase: :start} = state), do: %{state | phase: :prolog}
  defp misc(state), do: state

  defp open(%{phase: :after_root} = state, _, _, _),
    do: fail(state, :syntax, "multiple XML root elements")

  defp open(state, tag, attrs, empty) do
    check_limit(state, :max_depth, state.depth)
    state = charge(state)

    inherited =
      case state.stack do
        [] -> Namespaces.initial()
        [{_, _, scope} | _] -> scope
      end

    case Namespaces.resolve(tag, attrs, inherited) do
      {:ok, name, attributes, declarations, scope} ->
        element = %Element{name: name, attributes: attributes, namespaces: declarations}
        state = emit(state, {:start_element, element})

        state = %{
          state
          | phase: :content,
            depth: state.depth + 1,
            stack: [{tag, name, scope} | state.stack]
        }

        if empty, do: close(state, tag), else: state

      {:error, code, message} ->
        fail(state, code, message)
    end
  end

  defp close(%{stack: [{tag, name, _} | rest]} = state, tag) do
    phase = if rest == [], do: :after_root, else: :content
    emit(%{state | stack: rest, depth: state.depth - 1, phase: phase}, {:end_element, name})
  end

  defp close(state, _), do: fail(state, :mismatched_tag, "unexpected or mismatched XML end tag")

  defp emit(%{sink: %Builder{} = builder} = state, event),
    do: %{state | sink: Builder.push(builder, event)}

  defp emit(state, event), do: %{state | sink: [event | state.sink]}

  defp skip_space(<<c, rest::binary>>) when c in [9, 10, 13, 32], do: skip_space(rest)
  defp skip_space(rest), do: rest

  defp charge(state) do
    check_limit(state, :max_nodes, state.nodes + 1)
    %{state | nodes: state.nodes + 1}
  end

  defp check_limit(state, key, actual) do
    max = Map.fetch!(state.limits, key)

    if actual > max do
      fail(state, :limit_exceeded, "XML #{key} exceeded", %{limit: key, max: max, actual: actual})
    end
  end

  # Count UTF-8 code points and XML line breaks in the original token. CRLF
  # cannot straddle tokens, and split tokens are reassembled before this pass.
  defp validate(state, raw) do
    case position(raw, state.line, state.column) do
      {:error, rest, line, col} ->
        at = %{
          state
          | offset: state.offset + byte_size(raw) - byte_size(rest),
            line: line,
            column: col
        }

        fail(at, :invalid_character, "invalid UTF-8 or XML 1.0 character")

      pos ->
        pos
    end
  end

  defp position("", line, col), do: {line, col}
  defp position(<<"\r\n", rest::binary>>, line, _), do: position(rest, line + 1, 1)
  defp position(<<c, rest::binary>>, line, _) when c in [10, 13], do: position(rest, line + 1, 1)

  defp position(<<c, rest::binary>>, line, col) when c in 32..127 or c == 9,
    do: position(rest, line, col + 1)

  defp position(<<c::utf8, rest::binary>> = raw, line, col) do
    if Syntax.valid_char?(c), do: position(rest, line, col + 1), else: {:error, raw, line, col}
  end

  defp position(raw, line, col), do: {:error, raw, line, col}

  defp fail_at(state, raw, offset, code, message, details \\ %{}) do
    {line, col} = validate(state, binary_part(raw, 0, offset))

    fail(
      %{state | offset: state.offset + offset, line: line, column: col},
      code,
      message,
      details
    )
  end

  defp fail(state, code, message, details \\ %{}) do
    kind =
      if code in [:doctype, :unsupported_version, :unsupported_encoding],
        do: :unsupported,
        else: :parse

    error =
      Error.new(kind, code, message,
        backend: __MODULE__,
        format: :xml,
        details: details,
        location: %{offset: state.offset, line: state.line, column: state.column},
        path: Enum.reverse(Enum.map(state.stack, &elem(&1, 0)))
      )

    throw({__MODULE__, error})
  end
end
