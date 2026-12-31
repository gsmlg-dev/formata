defmodule Formata.XML.DTD.Lexer do
  @moduledoc false

  # Frame the bytes after <!DOCTYPE. A > only ends the declaration outside
  # the internal subset, and ] is inert in a literal, comment or PI.
  # Grammar and declaration contents are checked once the token is complete.
  def next("", mode), do: {:more, {:doctype, mode}}

  def next(<<">", rest::binary>>, :header), do: {:token, :doctype, rest}
  def next(<<"[", rest::binary>>, :header), do: next(rest, :subset)
  def next(<<"]", rest::binary>>, :subset), do: next(rest, :header)

  def next(<<q, rest::binary>>, mode) when mode in [:header, :subset] and q in [?", ?'],
    do: next(rest, {:literal, q, mode})

  def next(<<q, rest::binary>>, {:literal, q, mode}), do: next(rest, mode)
  def next(<<"<", rest::binary>>, :subset), do: next(rest, :open)
  def next(<<"?", rest::binary>>, :open), do: next(rest, :pi)
  def next(<<"!", rest::binary>>, :open), do: next(rest, :bang)
  def next(<<"-", rest::binary>>, :bang), do: next(rest, :dash)
  def next(<<"-", rest::binary>>, :dash), do: next(rest, :comment)
  def next(data, mode) when mode in [:open, :bang, :dash], do: next(data, :subset)

  def next(<<"?", rest::binary>>, :pi), do: next(rest, :question)
  def next(<<">", rest::binary>>, :question), do: next(rest, :subset)
  def next(data, :question), do: next(data, :pi)

  def next(<<"-", rest::binary>>, :comment), do: next(rest, :closing_dash)
  def next(<<"-", rest::binary>>, :closing_dash), do: next(rest, :double_dash)
  def next(data, :closing_dash), do: next(data, :comment)
  def next(<<">", rest::binary>>, :double_dash), do: next(rest, :subset)

  def next(rest, :double_dash),
    do: {:error, :syntax, "unexpected -- inside XML comment", byte_size(rest) + 2}

  def next(<<_, rest::binary>>, mode), do: next(rest, mode)
end
