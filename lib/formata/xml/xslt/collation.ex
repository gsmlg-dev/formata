defmodule Formata.XML.XSLT.Collation do
  @moduledoc false
  alias Formata.XML.XPath.Budget

  # A deterministic subset of Xalan's language-sensitive ordering. Never
  # consult the host locale. Resolve the language only once per sort.
  def mode(lang, first) do
    locale =
      case String.split(lang || "", "-", parts: 2) |> hd() |> String.downcase(:ascii) do
        "pl" -> :pl
        "ru" -> :ru
        _ -> :default
      end

    {:collation, locale, if(first == "upper-first", do: 1, else: 0)}
  end

  def key(text, {:collation, locale, lower}, state) do
    normalized = String.normalize(text, :nfd)
    state = Budget.string(state, normalized)
    folded = String.downcase(normalized)
    state = Budget.string(state, folded)

    # Compare the complete primary key before diacritics and spaces, then
    # break remaining ties by case. Canonically equal keys remain stable.
    {primary, secondary} = weights(folded, locale, "", "")

    tie =
      for <<cp::utf8 <- normalized>>, into: <<>> do
        if String.downcase(<<cp::utf8>>) == <<cp::utf8>>, do: <<lower>>, else: <<1 - lower>>
      end

    {{primary, secondary, tie}, Budget.string(state, primary)}
  end

  # The tailored letters have their own primary weight between the base
  # and the next letter. The base letter itself must carry the zero
  # weight so every "a..." sorts before every "ą..." regardless of suffix.
  @letters [
    {:pl, ?ą, ?a, 1},
    {:pl, ?ć, ?c, 1},
    {:pl, ?ę, ?e, 1},
    {:pl, ?ł, ?l, 1},
    {:pl, ?ń, ?n, 1},
    {:pl, ?ó, ?o, 1},
    {:pl, ?ś, ?s, 1},
    {:pl, ?ź, ?z, 1},
    {:pl, ?ż, ?z, 2},
    {:ru, ?ё, ?е, 1},
    {:ru, ?й, ?и, 1}
  ]

  for {lang, cp, base, index} <- @letters do
    token = String.normalize(<<cp::utf8>>, :nfd)

    defp weights(<<unquote(token), rest::binary>>, unquote(lang), a, b) do
      weights(
        rest,
        unquote(lang),
        <<a::binary, unquote(base)::utf8, unquote(index)>>,
        <<b::binary, 0>>
      )
    end
  end

  for {lang, _, base, 1} <- @letters do
    defp weights(<<unquote(base)::utf8, rest::binary>>, unquote(lang), a, b) do
      weights(rest, unquote(lang), <<a::binary, unquote(base)::utf8, 0>>, <<b::binary, 0>>)
    end
  end

  defp weights(<<cp::utf8, rest::binary>>, lang, a, b)
       when cp in [9, 10, 13, 32, ?-] or cp in 0x300..0x36F,
       do: weights(rest, lang, a, <<b::binary, cp::utf8>>)

  defp weights(<<cp::utf8, rest::binary>>, lang, a, b),
    do: weights(rest, lang, <<a::binary, cp::utf8>>, <<b::binary, 0>>)

  defp weights("", _, a, b), do: {a, b}
end
