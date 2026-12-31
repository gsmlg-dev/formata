defmodule Formata.XML.Markup do
  @moduledoc false

  alias Formata.XML.{Declaration, Encoding, ProcessingInstruction, References, Syntax}

  @type token ::
          {:start, binary, [{binary, binary}], boolean}
          | {:end, binary}
          | {:declaration, Declaration.t()}
          | {:pi, ProcessingInstruction.t()}
          | {:error, atom, binary, non_neg_integer}

  # The lexer has framed one markup token and checked its XML characters.
  # Retain suffixes of the original token to report pre-normalization offsets.
  @spec parse(binary, non_neg_integer) :: token
  def parse(token, max_attributes), do: parse(token, max_attributes, :decode)

  # DTD processing needs the lexical values, positions and the element name
  # together before it can resolve defaults, entities and namespace bindings.
  def parse(token, max_attributes, mode) do
    markup(token, {max_attributes, if(mode == :raw, do: byte_size(token))})
  catch
    {__MODULE__, code, message, left} ->
      {:error, code, message, byte_size(token) - left}
  end

  # For literal sections (PI, CDATA, comment), only XML §2.11 applies.
  # Keep a single append-only binary instead of one match per carriage return.
  @spec normalize_lines(binary) :: binary
  def normalize_lines(input) do
    case :binary.match(input, "\r") do
      :nomatch ->
        input

      {offset, _} ->
        <<prefix::binary-size(^offset), rest::binary>> = input
        normalize_lines(rest, prefix)
    end
  end

  defp normalize_lines("", acc), do: acc

  defp normalize_lines(<<"\r\n", rest::binary>>, acc),
    do: normalize_lines(rest, <<acc::binary, ?\n>>)

  defp normalize_lines(<<"\r", rest::binary>>, acc),
    do: normalize_lines(rest, <<acc::binary, ?\n>>)

  defp normalize_lines(<<byte, rest::binary>>, acc),
    do: normalize_lines(rest, <<acc::binary, byte>>)

  defp markup("</" <> input, _) do
    {name, rest} = name(input)

    case skip_space(rest) do
      ">" -> {:end, name}
      other -> syntax(other, "expected > after XML end tag name")
    end
  end

  defp markup("<?" <> input, _) do
    {target, rest} = name(input)

    cond do
      target == "xml" ->
        declaration(rest, :version, %Declaration{})

      not Syntax.valid_ncname?(target) or
          (byte_size(target) == 3 and String.downcase(target, :ascii) == "xml") ->
        syntax(input, "invalid XML processing instruction target")

      true ->
        {:pi, %ProcessingInstruction{target: target, data: pi_data(rest)}}
    end
  end

  defp markup("<" <> input, {max, size}) do
    {name, rest} = name(input)
    attributes(rest, name, [], max, size)
  end

  defp markup(input, _), do: syntax(input, "expected XML markup")

  defp attributes(rest, tag, attrs, remaining, size) do
    case skip_space(rest) do
      ">" ->
        {:start, tag, Enum.reverse(attrs), false}

      "/>" ->
        {:start, tag, Enum.reverse(attrs), true}

      ^rest ->
        syntax(rest, "expected whitespace before an XML attribute or the end of a tag")

      next ->
        {key, tail} = name(next)
        if remaining == 0, do: fail(next, :limit_exceeded, "XML max_attributes exceeded")
        {raw, pos, tail} = quoted_value(tail)

        pair =
          if size do
            {key, raw, size - byte_size(pos)}
          else
            case References.decode(raw, :attribute) do
              {:ok, value} ->
                {key, value}

              {:error, code, message, offset} ->
                throw({__MODULE__, code, message, byte_size(pos) - offset})
            end
          end

        attributes(tail, tag, [pair | attrs], remaining - 1, size)
    end
  end

  defp pi_data("?>"), do: ""

  defp pi_data(rest) do
    data = space(rest)

    case :binary.match(data, "?>") do
      {size, 2} when size + 2 == byte_size(data) ->
        data |> binary_part(0, size) |> normalize_lines()

      _ ->
        syntax(data, "expected the end of an XML processing instruction")
    end
  end

  # The declaration uses pseudo-attributes with a fixed order and no references.
  defp declaration(rest, stage, decl) do
    next = skip_space(rest)

    cond do
      next == "?>" and stage != :version ->
        {:declaration, decl}

      next == rest ->
        syntax(rest, "expected whitespace before XML declaration field")

      true ->
        {key, tail} = name(next)
        {value, pos, tail} = quoted_value(tail)

        case {stage, key} do
          {:version, "version"} ->
            check_version(value, pos)
            declaration(tail, :encoding, decl)

          {:encoding, "encoding"} ->
            encoding = check_encoding(value, pos)
            declaration(tail, :standalone, %{decl | encoding: encoding})

          {optional, "standalone"} when optional in [:encoding, :standalone] ->
            if value not in ["yes", "no"], do: syntax(pos, "standalone must be yes or no")
            declaration(tail, :end, %{decl | standalone: value == "yes"})

          _ ->
            syntax(next, "unexpected or out-of-order XML declaration field")
        end
    end
  end

  defp check_version("1.0", _), do: :ok

  defp check_version("1." <> digits, pos) do
    if digits != "" and decimal?(digits),
      do: fail(pos, :unsupported_version, "only XML version 1.0 is supported"),
      else: syntax(pos, "invalid XML version")
  end

  defp check_version(_, pos), do: syntax(pos, "invalid XML version")

  defp decimal?(<<>>), do: true
  defp decimal?(<<c, rest::binary>>) when c in ?0..?9, do: decimal?(rest)
  defp decimal?(_), do: false

  defp check_encoding(<<c, tail::binary>> = value, pos) when c in ?A..?Z or c in ?a..?z do
    if not encoding_tail?(tail), do: syntax(pos, "invalid XML encoding name")

    Encoding.name(value) || fail(pos, :unsupported_encoding, "unsupported XML encoding")
  end

  defp check_encoding(_, pos), do: syntax(pos, "invalid XML encoding name")

  defp encoding_tail?(<<>>), do: true

  defp encoding_tail?(<<c, rest::binary>>)
       when c in ?A..?Z or c in ?a..?z or c in ?0..?9 or c in [?., ?_, ?-],
       do: encoding_tail?(rest)

  defp encoding_tail?(_), do: false

  defp name(input) do
    case Syntax.take_name(input) do
      {"", _} -> syntax(input, "expected an XML name")
      pair -> pair
    end
  end

  defp quoted_value(input) do
    case skip_space(input) do
      "=" <> rest -> quoted(skip_space(rest))
      other -> syntax(other, "expected = after XML name")
    end
  end

  defp quoted(<<quote, rest::binary>>) when quote in [?", ?'] do
    case :binary.match(rest, <<quote>>) do
      {size, 1} ->
        <<value::binary-size(^size), _, tail::binary>> = rest
        {value, rest, tail}

      :nomatch ->
        syntax(rest, "unterminated XML attribute value")
    end
  end

  defp quoted(rest), do: syntax(rest, "expected a quoted XML attribute value")

  defp space(input) do
    case skip_space(input) do
      ^input -> syntax(input, "expected XML whitespace")
      rest -> rest
    end
  end

  defp skip_space(<<c, rest::binary>>) when c in [9, 10, 13, 32], do: skip_space(rest)
  defp skip_space(rest), do: rest

  defp syntax(rest, message), do: fail(rest, :syntax, message)
  defp fail(rest, code, message), do: throw({__MODULE__, code, message, byte_size(rest)})
end
