defmodule Formata.XML.Lexer do
  @moduledoc false

  alias Formata.XML.DTD.Lexer, as: DTDLexer

  def doctype?({:doctype, _}), do: true
  def doctype?(_), do: false

  # Frame one token at a time. Only the current mode crosses a chunk boundary.
  # Text ends just before "<", leaving it for the next call. A token is only
  # interpreted once, after its terminator has been recognized.
  def next(data, mode, dtd \\ :forbid)
  def next(<<"<", rest::binary>>, :idle, dtd), do: next(rest, :open, dtd)
  def next(data, :idle, _), do: scan(data, :text)
  def next("", mode, _), do: {:more, mode}

  def next(<<"?", rest::binary>>, :open, _), do: scan(rest, :pi)
  def next(<<"!", rest::binary>>, :open, dtd), do: next(rest, {:bang, ""}, dtd)
  def next(data, :open, _), do: scan(data, :tag)

  def next(<<byte, rest::binary>>, {:bang, seen}, dtd) do
    prefix = <<seen::binary, byte>>

    case prefix do
      "--" ->
        scan(rest, :comment)

      "[CDATA[" ->
        scan(rest, :cdata)

      "DOCTYPE" when dtd == :internal ->
        DTDLexer.next(rest, :header)

      "DOCTYPE" ->
        {:error, :doctype, "DOCTYPE declarations are disabled", byte_size(rest) + 9}

      _ ->
        if Enum.any?(["--", "[CDATA[", "DOCTYPE"], &String.starts_with?(&1, prefix)),
          do: next(rest, {:bang, prefix}, dtd),
          else: {:error, :syntax, "unexpected XML markup declaration", byte_size(rest) + 1}
    end
  end

  def next(data, {:doctype, mode}, :internal), do: DTDLexer.next(data, mode)
  def next(data, mode, _), do: scan(data, mode)

  defp scan("", mode), do: {:more, mode}

  defp scan(data, :text) do
    case :binary.match(data, "<") do
      :nomatch -> {:more, :text}
      {size, _} -> {:token, :text, binary_part(data, size, byte_size(data) - size)}
    end
  end

  defp scan(<<">", rest::binary>>, :tag), do: {:token, :markup, rest}
  defp scan(<<q, rest::binary>>, :tag) when q in [?', ?"], do: scan(rest, {:quoted, q})
  defp scan(<<q, rest::binary>>, {:quoted, q}), do: scan(rest, :tag)

  defp scan(<<"<", _::binary>> = rest, :tag),
    do: {:error, :syntax, "unexpected < inside a tag", byte_size(rest)}

  defp scan(<<"?", rest::binary>>, :pi), do: scan(rest, :question)
  defp scan(<<">", rest::binary>>, :question), do: {:token, :markup, rest}
  defp scan(data, :question), do: scan(data, :pi)

  defp scan(<<"-", rest::binary>>, :comment), do: scan(rest, :dash)
  defp scan(<<"-", rest::binary>>, :dash), do: scan(rest, :double_dash)
  defp scan(data, :dash), do: scan(data, :comment)
  defp scan(<<">", rest::binary>>, :double_dash), do: {:token, :comment, rest}

  defp scan(rest, :double_dash),
    do: {:error, :syntax, "unexpected -- inside XML comment", byte_size(rest) + 2}

  defp scan(<<"]", rest::binary>>, :cdata), do: scan(rest, :bracket)
  defp scan(<<"]", rest::binary>>, :bracket), do: scan(rest, :double_bracket)
  defp scan(data, :bracket), do: scan(data, :cdata)
  defp scan(<<">", rest::binary>>, :double_bracket), do: {:token, :cdata, rest}
  defp scan(<<"]", rest::binary>>, :double_bracket), do: scan(rest, :double_bracket)
  defp scan(data, :double_bracket), do: scan(data, :cdata)

  defp scan(<<_, rest::binary>>, mode), do: scan(rest, mode)
end
