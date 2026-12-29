defmodule Formata.XML.Lexer do
  @moduledoc false

  # Frame one token at a time. Only the current mode crosses a chunk boundary.
  # Text ends just before "<", leaving it for the next call. A token is only
  # interpreted once, after its terminator has been recognized.
  def next(<<"<", rest::binary>>, :idle), do: next(rest, :open)
  def next(data, :idle), do: next(data, :text)

  def next("", mode), do: {:more, mode}

  def next(data, :text) do
    case :binary.match(data, "<") do
      :nomatch -> {:more, :text}
      {size, _} -> {:token, :text, binary_part(data, size, byte_size(data) - size)}
    end
  end

  def next(<<"?", rest::binary>>, :open), do: next(rest, :pi)
  def next(<<"!", rest::binary>>, :open), do: next(rest, {:bang, ""})
  def next(data, :open), do: next(data, :tag)

  def next(<<byte, rest::binary>>, {:bang, seen}) do
    prefix = <<seen::binary, byte>>

    case prefix do
      "--" ->
        next(rest, :comment)

      "[CDATA[" ->
        next(rest, :cdata)

      "DOCTYPE" ->
        {:error, :doctype, "DOCTYPE declarations are not supported", byte_size(rest) + 9}

      _ ->
        if Enum.any?(["--", "[CDATA[", "DOCTYPE"], &String.starts_with?(&1, prefix)),
          do: next(rest, {:bang, prefix}),
          else: {:error, :syntax, "unexpected XML markup declaration", byte_size(rest) + 1}
    end
  end

  def next(<<">", rest::binary>>, :tag), do: {:token, :markup, rest}
  def next(<<q, rest::binary>>, :tag) when q in [?', ?"], do: next(rest, {:quoted, q})
  def next(<<q, rest::binary>>, {:quoted, q}), do: next(rest, :tag)

  def next(<<"<", _::binary>> = rest, :tag),
    do: {:error, :syntax, "unexpected < inside a tag", byte_size(rest)}

  def next(<<"?", rest::binary>>, :pi), do: next(rest, :question)
  def next(<<">", rest::binary>>, :question), do: {:token, :markup, rest}
  def next(data, :question), do: next(data, :pi)

  def next(<<"-", rest::binary>>, :comment), do: next(rest, :dash)
  def next(<<"-", rest::binary>>, :dash), do: next(rest, :double_dash)
  def next(data, :dash), do: next(data, :comment)
  def next(<<">", rest::binary>>, :double_dash), do: {:token, :comment, rest}

  def next(rest, :double_dash),
    do: {:error, :syntax, "unexpected -- inside XML comment", byte_size(rest) + 2}

  def next(<<"]", rest::binary>>, :cdata), do: next(rest, :bracket)
  def next(<<"]", rest::binary>>, :bracket), do: next(rest, :double_bracket)
  def next(data, :bracket), do: next(data, :cdata)
  def next(<<">", rest::binary>>, :double_bracket), do: {:token, :cdata, rest}
  def next(<<"]", rest::binary>>, :double_bracket), do: next(rest, :double_bracket)
  def next(data, :double_bracket), do: next(data, :cdata)

  def next(<<_, rest::binary>>, mode), do: next(rest, mode)
end
