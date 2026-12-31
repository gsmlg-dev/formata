defmodule Formata.XML.XPath.Parser do
  @moduledoc false

  alias Formata.Error
  alias Formata.XML.XPath.{Lexer, Values}

  @axes %{
    "ancestor" => :ancestor,
    "ancestor-or-self" => :ancestor_or_self,
    "attribute" => :attribute,
    "child" => :child,
    "descendant" => :descendant,
    "descendant-or-self" => :descendant_or_self,
    "following" => :following,
    "following-sibling" => :following_sibling,
    "namespace" => :namespace,
    "parent" => :parent,
    "preceding" => :preceding,
    "preceding-sibling" => :preceding_sibling,
    "self" => :self
  }

  @kinds %{
    "comment" => :comment,
    "processing-instruction" => :processing_instruction,
    "text" => :text,
    "node" => :node
  }

  @anywhere {:descendant_or_self, :node, []}

  # XPath 1.0 §§3.3–3.5. Union binds more tightly than unary minus.
  @unary 7
  @precedence %{
    "or" => 1,
    "and" => 2,
    "=" => 3,
    "!=" => 3,
    "<" => 4,
    "<=" => 4,
    ">" => 4,
    ">=" => 4,
    "+" => 5,
    "-" => 5,
    "*" => 6,
    "div" => 6,
    "mod" => 6,
    "|" => 8
  }

  @spec parse(binary, map, non_neg_integer) :: {:ok, term} | {:error, [Error.t(), ...]}
  def parse(source, namespaces, max_depth), do: parse(source, namespaces, max_depth, :xpath)

  def parse(source, namespaces, max_depth, dialect, origin \\ nil) do
    state = %{
      dialect: dialect,
      origin: origin,
      namespaces: namespaces,
      depth: 0,
      max_depth: max_depth
    }

    case Lexer.tokens(source) do
      {:ok, tokens} ->
        {ast, rest} = expr(tokens, state)
        expect(rest, :eof, "unexpected token after XPath expression")
        {:ok, ast}

      {:error, code, message, offset} ->
        fail(offset, code, message)
    end
  catch
    {__MODULE__, offset, code, message, details} ->
      {line, column} = position(binary_part(source, 0, offset), 1, 1)

      kind =
        if code in [:unsupported_function, :unsupported_axis],
          do: :unsupported,
          else: :parse

      Error.error(kind, code, message,
        backend: __MODULE__,
        format: :xml,
        location: %{offset: offset, line: line, column: column},
        details: details
      )
  end

  defp expr(tokens, state, min_precedence \\ 1) do
    {left, rest} =
      case tokens do
        [{"-", offset} | rest] when min_precedence <= @unary ->
          {value, tail} = expr(rest, nest(state, offset), @unary)
          {{:negate, value}, tail}

        _ ->
          path(tokens, state)
      end

    infix(left, rest, state, min_precedence)
  end

  defp infix(left, [{op, _} | rest] = tokens, state, min_precedence) do
    case Map.fetch(@precedence, op) do
      {:ok, precedence} when precedence >= min_precedence ->
        {right, tail} = expr(rest, state, precedence + 1)
        infix({:binary, op, left, right}, tail, state, min_precedence)

      _ ->
        {left, tokens}
    end
  end

  # A bare slash is itself a complete expression. A double slash always
  # requires a subsequent step. Paths preserve the scope of every predicate.
  defp path([{"/", _} | rest], state) do
    case rest do
      [{{:name, _, _}, _} | _] -> steps(rest, state, :root, [])
      [{token, _} | _] when token in [:any, ".", "..", "@"] -> steps(rest, state, :root, [])
      _ -> {{:path, :root, []}, rest}
    end
  end

  defp path([{"//", _} | rest], state), do: steps(rest, state, :root, [@anywhere])

  defp path([{"(", offset} | rest], state) do
    {value, rest} = expr(rest, nest(state, offset))
    filter(value, expect(rest, ")", "expected ) after XPath expression"), state)
  end

  defp path([{{:literal, value}, _} | rest], state), do: filter(value, rest, state)

  defp path([{{:number, digits}, _} | rest], state),
    do: filter(Values.number(digits), rest, state)

  defp path([{{:var, prefix, local}, offset} | rest], state) do
    name = {namespace(prefix, offset, state), local}
    filter({:var, name}, rest, state)
  end

  defp path([{{:name, nil, name}, offset}, {"(", _} | rest], state)
       when not is_map_key(@kinds, name) do
    arity =
      case state.dialect do
        :xslt -> Formata.XML.XSLT.Functions.arity(name)
        _ -> Values.arity(name)
      end

    if arity == :unknown, do: fail(offset, :unsupported_function, "unsupported XPath function")
    nested = nest(state, offset)

    {args, rest} =
      case rest do
        [{")", _} | tail] -> {[], tail}
        _ -> arguments(rest, nested, [])
      end

    actual = length(args)

    unless actual in arity do
      fail(offset, :invalid_arity, "wrong number of XPath function arguments", %{
        function: name,
        actual: actual
      })
    end

    expr =
      case name do
        "document" ->
          {:document, state.origin, args}

        "key" ->
          {:key, state.namespaces, args}

        "format-number" ->
          {:format_number, state.namespaces, args}

        f
        when f in ~w(system-property function-available element-available unparsed-entity-uri) ->
          {:xslt_function, f, state.namespaces, args}

        "current" ->
          :current

        _ ->
          {:call, name, args}
      end

    filter(expr, rest, state)
  end

  # An extension may be guarded by function-available(). Only a call
  # that is actually evaluated is an error. No extension code is loaded.
  defp path([{{:name, prefix, local}, offset}, {"(", _} | rest], %{dialect: :xslt} = state)
       when is_binary(prefix) and is_binary(local) do
    uri = namespace(prefix, offset, state)
    nested = nest(state, offset)

    {args, rest} =
      case rest do
        [{")", _} | tail] -> {[], tail}
        _ -> arguments(rest, nested, [])
      end

    filter({:extension, {uri, local}, args}, rest, state)
  end

  defp path([{{:name, prefix, local}, offset}, {"(", _} | _], state)
       when is_binary(prefix) and is_binary(local) do
    namespace(prefix, offset, state)
    fail(offset, :unsupported_function, "extension functions are unsupported")
  end

  defp path(tokens, state), do: steps(tokens, state, :context, [])

  defp arguments(tokens, state, acc) do
    {value, rest} = expr(tokens, state)

    case rest do
      [{",", _} | tail] -> arguments(tail, state, [value | acc])
      _ -> {Enum.reverse([value | acc]), expect(rest, ")", "expected , or ) after argument")}
    end
  end

  # Parenthesized node-sets are filtered globally in document order. Predicates
  # attached to a location step instead run per context node in axis order.
  defp filter(expr, tokens, state) do
    {predicates, rest} = predicates(tokens, state, [])
    base = if predicates == [], do: expr, else: {:filter, expr, predicates}

    case rest do
      [{"/", _} | tail] -> steps(tail, state, base, [])
      [{"//", _} | tail] -> steps(tail, state, base, [@anywhere])
      _ -> {base, rest}
    end
  end

  defp steps(tokens, state, base, acc) do
    {step, rest} = step(tokens, state)

    case rest do
      [{"/", _} | tail] -> steps(tail, state, base, [step | acc])
      [{"//", _} | tail] -> steps(tail, state, base, [@anywhere, step | acc])
      _ -> {{:path, base, Enum.reverse([step | acc])}, rest}
    end
  end

  defp step([{".", _} | rest], _), do: {{:self, :node, []}, rest}
  defp step([{"..", _} | rest], _), do: {{:parent, :node, []}, rest}
  defp step([{"@", _} | rest], state), do: step(:attribute, rest, state)

  defp step([{{:name, nil, axis}, offset}, {"::", _} | rest], state) do
    case Map.fetch(@axes, axis) do
      {:ok, axis} -> step(axis, rest, state)
      :error -> fail(offset, :unsupported_axis, "unsupported XPath axis")
    end
  end

  defp step(tokens, state), do: step(:child, tokens, state)

  defp step(axis, tokens, state) do
    {test, rest} = node_test(tokens, state)
    {predicates, rest} = predicates(rest, state, [])
    {{axis, test, predicates}, rest}
  end

  defp node_test([{:any, _} | rest], _), do: {:any, rest}

  defp node_test(
         [{{:name, nil, "processing-instruction"}, _}, {"(", _}, {{:literal, target}, _} | rest],
         _
       ),
       do: {{:processing_instruction, target}, expect(rest, ")", "expected ) after target")}

  defp node_test([{{:name, nil, kind}, _}, {"(", _} | rest], _) when is_map_key(@kinds, kind),
    do: {Map.fetch!(@kinds, kind), expect(rest, ")", "expected ) after node test")}

  defp node_test([{{:name, prefix, local}, offset} | rest], state),
    do: {{:name, namespace(prefix, offset, state), local}, rest}

  defp node_test([{_, offset} | _], _), do: fail(offset, :syntax, "expected XPath node test")

  defp namespace(nil, _, _), do: nil

  defp namespace(prefix, offset, state) do
    case Map.fetch(state.namespaces, prefix) do
      {:ok, uri} ->
        uri

      :error ->
        fail(offset, :unbound_prefix, "undeclared XPath namespace prefix", %{prefix: prefix})
    end
  end

  defp predicates([{"[", offset} | rest], state, acc) do
    {expr, rest} = expr(rest, nest(state, offset))
    tail = expect(rest, "]", "expected ] after XPath predicate")
    predicates(tail, state, [expr | acc])
  end

  defp predicates(tokens, _, acc), do: {Enum.reverse(acc), tokens}

  defp expect([{token, _} | rest], token, _), do: rest
  defp expect([{_, offset} | _], _, message), do: fail(offset, :syntax, message)

  defp nest(%{depth: depth, max_depth: max}, offset) when depth >= max,
    do:
      fail(offset, :limit_exceeded, "XPath max_depth exceeded", %{
        limit: :max_depth,
        max: max,
        actual: depth + 1
      })

  defp nest(state, _), do: %{state | depth: state.depth + 1}

  defp position("", line, column), do: {line, column}
  defp position(<<"\r\n", rest::binary>>, line, _), do: position(rest, line + 1, 1)
  defp position(<<c, rest::binary>>, line, _) when c in [10, 13], do: position(rest, line + 1, 1)
  defp position(<<_::utf8, rest::binary>>, line, column), do: position(rest, line, column + 1)

  defp fail(offset, code, message, details \\ %{}),
    do: throw({__MODULE__, offset, code, message, details})
end
