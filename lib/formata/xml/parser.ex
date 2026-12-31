defmodule Formata.XML.Parser do
  @moduledoc false

  alias Formata.Error
  alias Formata.XML.DTD
  alias Formata.XML.DTD.{Attribute, Entity}

  alias Formata.XML.{
    Builder,
    CDATA,
    Comment,
    Element,
    Encoding,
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
    :dtd,
    :entity_floor,
    text: [],
    encoding: :detect,
    carry: "",
    phase: :start,
    stack: [],
    depth: 0,
    nodes: 0,
    mode: :idle,
    pieces: [],
    blocks: [],
    count: 0,
    pending_bytes: 0,
    bytes: 0,
    offset: 0,
    line: 1,
    column: 1
  ]

  def new(limits), do: %__MODULE__{limits: limits, sink: []}

  # Standalone declarations follow the same grammar, default resolution
  # and error positions as declarations parsed in a document.
  def parse_doctype(raw, limits) do
    state = %{new(limits) | encoding: :utf8}
    check_limit(state, :max_bytes, byte_size(raw))
    check_limit(state, :max_dtd_bytes, byte_size(raw))
    validate(state, raw)

    case Lexer.next(raw, :idle, :internal) do
      {:token, :doctype, ""} ->
        %{sink: [{:doctype, ast}]} = interpret(state, :doctype, raw)
        {:ok, ast}

      {:error, code, message, left} ->
        fail_at(state, raw, byte_size(raw) - left, code, message)

      {:more, {:doctype, _}} ->
        fail_at(state, raw, byte_size(raw), :incomplete, "unfinished DOCTYPE")

      _ ->
        fail(state, :syntax, "expected a single XML document type declaration")
    end
  catch
    {__MODULE__, error} -> {:error, [error]}
  end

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
    {:ok, input(%{state | bytes: bytes}, chunk)}
  catch
    {__MODULE__, error} -> {:error, [error]}
  end

  def finish(state) do
    state =
      case state do
        %{encoding: :detect, carry: bytes} -> start(state, bytes, Encoding.at_eof(bytes))
        _ -> state
      end

    # Resolving a short prefix at EOF can itself leave an odd UTF-16 byte.
    if state.carry != "", do: invalid_unit(state)

    state =
      case state.mode do
        :idle ->
          state

        :text ->
          token(state, :text, "")

        _ ->
          pending = combine(state, "")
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

  defp input(state, ""), do: state

  defp input(%{encoding: enc} = state, data) when enc in [:default, :utf8],
    do: scan(state, data)

  # A partial signature must never force a copy of the following chunk.
  defp input(%{encoding: :detect, carry: prefix} = state, chunk) when prefix != "" do
    n = min(4 - byte_size(prefix), byte_size(chunk))
    <<part::binary-size(^n), rest::binary>> = chunk
    state |> detect(prefix <> part) |> input(rest)
  end

  defp input(%{encoding: :detect} = state, chunk), do: detect(state, chunk)

  # Bound each transcoding allocation regardless of the caller's chunk size.
  defp input(state, <<part::binary-size(8192), tail::binary>>) do
    state |> transcode(part) |> input(tail)
  end

  defp input(state, data), do: transcode(state, data)

  defp detect(state, data) do
    case Encoding.detect(data) do
      :more -> %{state | carry: :binary.copy(data)}
      :unsupported -> fail(state, :unsupported_encoding, "UTF-32 XML is unsupported")
      detected -> start(state, data, detected)
    end
  end

  defp start(state, data, {enc, skip}) do
    bytes = binary_part(data, skip, byte_size(data) - skip)
    input(%{state | encoding: enc, carry: "", offset: skip}, bytes)
  end

  defp transcode(state, data) do
    bytes = if state.carry == "", do: data, else: state.carry <> data
    state = %{state | carry: ""}

    case Encoding.decode(state.encoding, bytes) do
      decoded when is_binary(decoded) -> scan(state, decoded)
      {:incomplete, decoded, carry} -> scan(%{state | carry: carry}, decoded)
      {:error, prefix} -> invalid_unit(scan(state, prefix))
    end
  end

  defp invalid_unit(state) do
    pending = combine(state, "")

    fail_at(
      state,
      pending,
      byte_size(pending),
      :invalid_character,
      "invalid or truncated XML input character"
    )
  end

  defp scan(state, ""), do: state

  defp scan(state, data) do
    case Lexer.next(data, state.mode, state.limits.dtd) do
      {:more, mode} ->
        n = state.pending_bytes + byte_size(data)
        check_frame(state, n, Lexer.doctype?(mode))
        buffer(%{state | mode: mode, pending_bytes: n}, data)

      {:token, kind, rest} ->
        size = byte_size(data) - byte_size(rest)
        check_frame(state, state.pending_bytes + size, kind == :doctype)
        part = binary_part(data, 0, size)
        next = token(state, kind, part)

        # Only an ASCII-compatible XML declaration can switch decoding
        # mid-feed. In UTF-16 the entire block is already transcoded.
        if state.encoding == :default and next.encoding in [:latin1, :ascii],
          do: input(next, rest),
          else: scan(next, rest)

      {:error, code, message, remaining} ->
        offset = state.pending_bytes + byte_size(data) - remaining
        # The first byte of a bad delimiter can be in an earlier chunk.
        # Inside a DTD the only framing error is "--" followed by a non->.
        # The third byte triggers the error, even when the dashes were split.
        raw = combine(state, data)

        if state.limits.dtd == :internal and match?("<!DOCTYPE" <> _, raw),
          do: check_frame(state, offset + 3, true),
          else: check_token(state, offset)

        fail_at(state, raw, offset, code, message)
    end
  end

  defp check_frame(state, n, false), do: check_token(state, n)

  defp check_frame(%{limits: limits} = state, n, true) do
    # Report the first byte past the tighter limit, independent of chunking.
    case limits do
      %{max_token_bytes: max} when max <= limits.max_dtd_bytes ->
        check_limit(state, :max_token_bytes, min(n, max + 1))

      _ ->
        check_limit(state, :max_dtd_bytes, min(n, limits.max_dtd_bytes + 1))
    end
  end

  defp check_token(%{limits: %{max_token_bytes: _}} = state, n),
    do: check_limit(state, :max_token_bytes, n)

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
    state = %{state | mode: :idle, pieces: [], blocks: [], count: 0, pending_bytes: 0}
    {line, column} = validate(state, raw)
    next = interpret(state, kind, raw)

    if match?({:explicit, _}, next.encoding),
      do: fail(state, :unsupported_encoding, "missing UTF-16LE or UTF-16BE declaration")

    offset = state.offset + Encoding.source_size(state.encoding, raw)
    %{next | offset: offset, line: line, column: column}
  end

  defp interpret(state, kind, raw) do
    accept(state, kind, raw)
  catch
    {DTD.Limits, code, message, at, details} -> fail_at(state, raw, at, code, message, details)
  end

  defp accept(%{phase: phase, dtd: nil} = state, :doctype, raw) when phase in [:start, :prolog] do
    case DTD.Parser.parse(raw, state.limits) do
      {:ok, ast} ->
        dtd = DTD.Runtime.new(ast, state.limits)
        emit(%{state | phase: :prolog, dtd: dtd}, {:doctype, ast})

      {:error, code, message, at, details} ->
        fail_at(state, raw, at, code, message, details)
    end
  end

  defp accept(state, :doctype, _),
    do: fail(state, :syntax, "DOCTYPE may occur only once before the document element")

  defp accept(state, :text, ""), do: state

  defp accept(%{phase: :content, dtd: %DTD.Runtime{}} = state, :text, raw) do
    state |> content(raw, 0) |> flush_text()
  end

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
    # A CR introduced by a character reference in an entity cannot be
    # preserved as literal CDATA by the XML writer. Retain it as text.
    if state.entity_floor && String.contains?(value, "\r") do
      append_text(state, value)
    else
      emit(charge(flush_text(state)), {:cdata, %CDATA{value: Markup.normalize_lines(value)}})
    end
  end

  defp accept(state, :cdata, _), do: fail(state, :syntax, "CDATA outside the XML root")

  defp accept(state, :markup, raw) do
    mode = if state.dtd, do: :raw, else: :decode

    case Markup.parse(raw, state.limits.max_attributes, mode) do
      {:start, tag, attrs, empty} ->
        {attrs, dtd} =
          if state.dtd, do: Attribute.resolve(state.dtd, tag, attrs), else: {attrs, nil}

        open(%{state | dtd: dtd}, tag, attrs, empty)

      {:end, tag} ->
        close(state, tag)

      {:pi, node} ->
        emit(charge(misc(state)), {:processing_instruction, node})

      {:declaration, decl} when state.phase == :start ->
        case Encoding.resolve(state.encoding, decl.encoding) do
          :mismatch ->
            {at, _} = :binary.match(raw, if(decl.encoding, do: "encoding", else: "?>"))

            fail_at(
              state,
              raw,
              at,
              :unsupported_encoding,
              "XML declaration conflicts with the input encoding or BOM",
              %{declared: decl.encoding}
            )

          enc ->
            normalized = if decl.encoding, do: %{decl | encoding: "UTF-8"}, else: decl
            emit(%{state | phase: :prolog, encoding: enc}, {:declaration, normalized})
        end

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

  # Adjacent literal and replacement text belongs to one XML text node.
  # Keep pieces reversed across nested entities and flatten once per node.
  defp content(state, raw, base) do
    mode = if state.entity_floor, do: :entity_text, else: :dtd_text

    case References.next(raw, mode) do
      {:ok, text} ->
        append_text(state, text)

      {:error, code, message, at} ->
        DTD.Limits.fail(code, message, base + at)

      {:entity, before, name, rest, at} ->
        state = state |> append_text(before) |> include(name, base + at)
        content(state, rest, base + byte_size(raw) - byte_size(rest))
    end
  end

  defp append_text(state, ""), do: state
  defp append_text(%{text: []} = state, part), do: %{charge(state) | text: [part]}
  defp append_text(state, part), do: %{state | text: [part | state.text]}

  defp flush_text(%{text: []} = state), do: state
  defp flush_text(%{text: [one]} = state), do: emit(%{state | text: []}, {:text, one})

  defp flush_text(state) do
    text = state.text |> Enum.reverse() |> IO.iodata_to_binary()
    emit(%{state | text: []}, {:text, text})
  end

  # Parse each replacement as a separate, balanced content fragment. The
  # caller's namespace scope and all node, attribute and entity budgets apply.
  # Diagnostics refer to the outer reference in the original input.
  defp include(state, name, at) do
    {value, dtd} = Entity.enter(state.dtd, name, at)
    nested = fragment(%{state | dtd: dtd, entity_floor: state.depth}, value)
    if nested.depth != state.depth, do: fail(nested, :syntax, "unclosed element in XML entity")
    %{nested | entity_floor: state.entity_floor, dtd: Entity.leave(nested.dtd)}
  catch
    {DTD.Limits, code, message, _, details} -> DTD.Limits.fail(code, message, at, details)
    {__MODULE__, error} -> DTD.Limits.fail(error.code, error.message, at, error.details)
  end

  defp fragment(state, ""), do: state

  defp fragment(state, data) do
    case Lexer.next(data, :idle) do
      {:token, kind, rest} ->
        size = byte_size(data) - byte_size(rest)
        check_token(state, size)
        raw = binary_part(data, 0, size)

        next =
          case kind do
            :text -> content(state, raw, 0)
            :cdata -> accept(state, kind, raw)
            _ -> accept(flush_text(state), kind, raw)
          end

        fragment(next, rest)

      {:more, :text} ->
        check_token(state, byte_size(data))
        content(state, data, 0)

      {:more, _} ->
        fail(state, :syntax, "incomplete markup in XML entity")

      {:error, code, message, _} ->
        fail(state, code, message)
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

  defp close(%{depth: depth, entity_floor: depth} = state, _),
    do: fail(state, :syntax, "an entity cannot close an enclosing element")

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
        prefix = binary_part(raw, 0, byte_size(raw) - byte_size(rest))
        offset = state.offset + Encoding.source_size(state.encoding, prefix)
        at = %{state | offset: offset, line: line, column: col}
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
    prefix = binary_part(raw, 0, offset)
    {line, col} = validate(state, prefix)

    fail(
      %{
        state
        | offset: state.offset + Encoding.source_size(state.encoding, prefix),
          line: line,
          column: col
      },
      code,
      message,
      details
    )
  end

  defp fail(state, code, message, details \\ %{}) do
    kind =
      if code in [
           :doctype,
           :unsupported_version,
           :unsupported_encoding,
           :unsupported_dtd,
           :external_entity
         ],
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
