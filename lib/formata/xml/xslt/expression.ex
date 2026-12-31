defmodule Formata.XML.XSLT.Expression do
  @moduledoc false

  alias Formata.XML.{Name, Syntax, XSLT}
  alias Formata.XML.XPath.{Lexer, Parser}

  def parse(text, context) do
    if byte_size(text) > 16_384,
      do: XSLT.fail(:limit_exceeded, "XSLT expression exceeds 16,384 bytes")

    case Parser.parse(text, context.scope, 64, :xslt, context.origin) do
      {:ok, expression} ->
        check_variables(expression, context)
        expression

      {:error, [error | _]} ->
        XSLT.fail(error.code, "invalid XPath in stylesheet: " <> error.message, %{xpath: error})
    end
  end

  defp check_variables({:key, _, _}, %{defining_key: true}),
    do: XSLT.fail(:invalid_stylesheet, "key() is forbidden in a key declaration")

  defp check_variables(:current, %{pattern: true}),
    do: XSLT.fail(:invalid_pattern, "current() is forbidden in a match pattern")

  defp check_variables({:var, name}, ctx) do
    unless MapSet.member?(ctx.locals, name) or MapSet.member?(ctx.globals, name),
      do: XSLT.fail(:unbound_variable, "unbound stylesheet variable", %{name: name})
  end

  defp check_variables(tuple, ctx) when is_tuple(tuple),
    do: check_variables(Tuple.to_list(tuple), ctx)

  defp check_variables(list, ctx) when is_list(list),
    do: Enum.each(list, &check_variables(&1, ctx))

  defp check_variables(_, _), do: :ok

  # Match the union branches independently. Each branch has its own default
  # priority. Relative patterns can start at any parent in the document.
  def patterns(text, ctx) do
    ast =
      parse(text, Map.merge(ctx, %{globals: MapSet.new(), locals: MapSet.new(), pattern: true}))

    # The XPath parser erases parentheses and normalizes // to a step.
    # XSLT patterns allow the abbreviation but forbid an explicit axis
    # of this kind and grouping parentheses outside of predicates.
    {:ok, tokens} = Lexer.tokens(text)
    check_tokens(tokens, 0)
    branches(ast, [])
  end

  defp check_tokens([], _), do: :ok
  defp check_tokens([{"[", _} | rest], depth), do: check_tokens(rest, depth + 1)
  defp check_tokens([{"]", _} | rest], depth), do: check_tokens(rest, depth - 1)

  defp check_tokens([{{:name, nil, "descendant-or-self"}, _}, {"::", _} | _], 0),
    do: invalid_pattern()

  defp check_tokens([{{:name, nil, kind}, _}, {"(", _} | rest], 0) when kind in ["id", "key"],
    do: check_tokens(rest, 0)

  defp check_tokens([{{:name, nil, kind}, _}, {"(", _} | rest], 0)
       when kind in ~w(node text comment processing-instruction), do: check_tokens(rest, 0)

  defp check_tokens([{"(", _} | _], 0), do: invalid_pattern()
  defp check_tokens([_ | rest], depth), do: check_tokens(rest, depth)

  defp branches({:binary, "|", a, b}, acc), do: branches(a, branches(b, acc))

  defp branches({:key, _, [name, value]} = base, acc) when is_binary(name) and is_binary(value),
    do: [{base, 0.5} | acc]

  defp branches({:call, "id", [id]} = base, acc) when is_binary(id), do: [{base, 0.5} | acc]

  defp branches({:path, base, steps} = path, acc) do
    unless base in [:root, :context], do: branches(base, [])

    Enum.each(steps, fn
      {axis, _, _} when axis in [:child, :attribute] -> :ok
      {:descendant_or_self, :node, []} -> :ok
      _ -> invalid_pattern()
    end)

    if match?({:descendant_or_self, _, _}, List.last(steps)), do: invalid_pattern()

    query =
      if base == :context,
        do: {:path, :root, [{:descendant_or_self, :node, []} | steps]},
        else: path

    [{query, priority(path)} | acc]
  end

  defp branches(_, _), do: invalid_pattern()

  defp invalid_pattern,
    do: XSLT.fail(:invalid_pattern, "expected a child or attribute match pattern")

  defp priority({:path, :context, [{_, test, []}]}), do: case_priority(test)
  defp priority(_), do: 0.5
  defp case_priority({:name, _, :any}), do: -0.25
  defp case_priority({:name, _, _}), do: 0.0
  defp case_priority({:processing_instruction, _}), do: 0.0
  defp case_priority(_), do: -0.5

  # Quoted literals in an XPath may themselves contain both braces.
  # Outside expressions, doubled braces represent one literal brace.
  def avt(text, ctx) do
    if byte_size(text) > 16_384 and String.contains?(text, ["{", "}"]),
      do: XSLT.fail(:limit_exceeded, "XSLT attribute template exceeds 16,384 bytes")

    scan(text, [], ctx)
  end

  defp scan("", tokens, _), do: Enum.reverse(tokens)
  defp scan("{{" <> rest, tokens, ctx), do: scan(rest, ["{" | tokens], ctx)
  defp scan("}}" <> rest, tokens, ctx), do: scan(rest, ["}" | tokens], ctx)
  defp scan("}" <> _, _, _), do: invalid_avt()

  defp scan("{" <> rest, tokens, ctx) do
    tail = close(rest, nil)
    expr = binary_part(rest, 0, byte_size(rest) - byte_size(tail) - 1)
    scan(tail, [{:expr, parse(expr, ctx)} | tokens], ctx)
  end

  defp scan(text, tokens, ctx) do
    case :binary.match(text, ["{", "}"]) do
      :nomatch ->
        Enum.reverse([text | tokens])

      {n, _} ->
        <<literal::binary-size(^n), rest::binary>> = text
        scan(rest, [literal | tokens], ctx)
    end
  end

  defp close("}" <> rest, nil), do: rest
  defp close("{" <> _, nil), do: invalid_avt()
  defp close(<<q, rest::binary>>, nil) when q in [?", ?'], do: close(rest, q)
  defp close(<<q, rest::binary>>, q), do: close(rest, nil)
  defp close(<<_, rest::binary>>, q), do: close(rest, q)
  defp close("", _), do: invalid_avt()
  defp invalid_avt, do: XSLT.fail(:invalid_avt, "unmatched brace in attribute value template")

  def key(value, scope) do
    %Name{local: local, uri: uri} = name(value, :attribute, nil, scope)
    {uri, local}
  end

  # Only computed names can recover. Static QName references (e.g. keys,
  # variables and attribute sets) must still resolve when compiling.
  # A supplied namespace may give an attribute an expanded name even
  # when the requested prefix cannot be used for serialization (§7.1.3).
  def computed_name("xmlns:" <> local, :attribute, uri, scope, :xalan)
      when is_binary(uri) and uri != "" do
    if Syntax.valid_ncname?(local), do: computed_name(local, :attribute, uri, scope, :xalan)
  end

  def computed_name(value, kind, uri, scope, compatibility) do
    case name(value, kind, uri, scope) do
      %Name{prefix: nil, local: "xmlns"} when kind == :attribute and compatibility == :xalan ->
        nil

      name ->
        name
    end
  catch
    {:xslt, %{code: code}}
    when compatibility == :xalan and code in [:invalid_name, :unbound_prefix] ->
      nil
  end

  def name(value, kind, uri, scope) do
    {prefix, local} =
      case :binary.split(value, ":") do
        [local] -> {nil, local}
        [prefix, local] -> {prefix, local}
      end

    unless (is_nil(prefix) or Syntax.valid_ncname?(prefix)) and Syntax.valid_ncname?(local) and
             prefix != "xmlns",
           do: XSLT.fail(:invalid_name, "invalid stylesheet QName")

    uri =
      cond do
        uri == "" ->
          nil

        is_binary(uri) ->
          uri

        prefix != nil ->
          scope[prefix] ||
            XSLT.fail(:unbound_prefix, "unbound stylesheet prefix", %{prefix: prefix})

        kind == :element ->
          scope[nil]

        true ->
          nil
      end

    if uri == "http://www.w3.org/2000/xmlns/" or
         (uri && String.contains?(uri, [" ", "\t", "\r", "\n"])),
       do: XSLT.fail(:invalid_namespace, "invalid computed namespace URI")

    prefix =
      cond do
        is_nil(uri) -> nil
        uri == "http://www.w3.org/XML/1998/namespace" -> "xml"
        prefix == "xml" -> XSLT.fail(:invalid_namespace, "reserved xml prefix")
        true -> prefix
      end

    %Name{prefix: prefix, local: local, uri: uri}
  end
end
