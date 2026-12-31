defmodule Formata.XML.DTD.ContentModel do
  @moduledoc false

  import Formata.XML.DTD.Tokens

  # XML 1.0 Fifth Edition [46]–[51]. Mixed content is legal only at the
  # outermost level. Nested particles are always children content models.
  @spec parse(binary(), non_neg_integer()) :: {Formata.XML.DTD.AST.Element.model(), binary()}
  def parse("EMPTY" <> rest, _), do: {:empty, rest}
  def parse("ANY" <> rest, _), do: {:any, rest}

  def parse("(" <> tail = input, max) do
    check_limit(input, :max_dtd_depth, max, 1)

    case skip(tail) do
      "#PCDATA" <> rest -> mixed(skip(rest), [])
      rest -> group(rest, max, 1)
    end
  end

  def parse(input, _), do: syntax(input, "expected an XML element content model")

  defp mixed("|" <> rest, names) do
    {name, tail} = qname(skip(rest))
    mixed(skip(tail), [name | names])
  end

  defp mixed(")*" <> rest, names), do: {{:zero_or_more, {:mixed, Enum.reverse(names)}}, rest}
  defp mixed(")" <> rest, []), do: {{:mixed, []}, rest}
  defp mixed(rest, _), do: syntax(rest, "invalid mixed content model")

  defp group(input, max, depth) do
    {child, rest} = particle(input, max, depth)
    siblings(skip(rest), max, depth, nil, [child])
  end

  defp siblings(")" <> rest, _, _, separator, children) do
    kind = if separator == ?|, do: :choice, else: :sequence
    occurrence(rest, {kind, Enum.reverse(children)})
  end

  defp siblings(<<sep, rest::binary>>, max, depth, previous, children)
       when sep in [?|, ?,] and previous in [nil, sep] do
    {child, tail} = particle(skip(rest), max, depth)
    siblings(skip(tail), max, depth, sep, [child | children])
  end

  defp siblings(rest, _, _, _, _), do: syntax(rest, "expected a matching separator or )")

  defp particle("(" <> rest = input, max, depth) do
    check_limit(input, :max_dtd_depth, max, depth + 1)
    group(skip(rest), max, depth + 1)
  end

  defp particle(input, _, _) do
    {name, rest} = qname(input)
    occurrence(rest, {:name, name})
  end

  defp occurrence("?" <> rest, model), do: {{:optional, model}, rest}
  defp occurrence("*" <> rest, model), do: {{:zero_or_more, model}, rest}
  defp occurrence("+" <> rest, model), do: {{:one_or_more, model}, rest}
  defp occurrence(rest, model), do: {model, rest}
end
