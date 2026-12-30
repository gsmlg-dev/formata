defmodule Formata.Schema.XMLSchema.Pattern do
  @moduledoc false

  # XML Schema 1.0 Part 2, Appendix F. Compile the grammar to a Thompson
  # automaton. The only Regex operations below classify a single codepoint
  # against fixed Unicode properties. Schema text never reaches a PCRE parser.
  alias Formata.Schema.XMLSchema.Names
  alias Formata.Schema.XMLSchema.Pattern.{Blocks, Legacy}
  alias Formata.XML.Syntax

  @max_bytes 4096
  @max_depth 32
  @max_size 4096
  @max_work 2_000_000
  @categories ~w(L Lu Ll Lt Lm Lo M Mn Mc Me N Nd Nl No P Pc Pd Ps Pe Pi Pf Po Z Zs Zl Zp S Sm Sc Sk So C Cc Cf Co Cn)
  @type t :: {non_neg_integer, tuple}
  @type failure :: {:error, atom, String.t()}

  @spec compile(binary) :: {:ok, t} | failure
  @spec compile(binary, :standard | :legacy) :: {:ok, t} | failure
  def compile(source, mode \\ :standard)

  def compile(source, mode) when is_binary(source) and mode in [:standard, :legacy] do
    if byte_size(source) > @max_bytes, do: limit("source exceeds 4096 bytes")
    unless Syntax.valid_chars?(source), do: invalid("invalid XML character")

    {ast, rest} = expression(String.to_charlist(source), {0, mode}, [])
    if rest != [], do: invalid("unmatched closing parenthesis")
    if size_of(ast) > @max_size, do: limit("expanded pattern exceeds 4096 units")

    {start, states} = emit(ast, 0, %{0 => :accept})
    program = for i <- 0..(map_size(states) - 1), do: Map.fetch!(states, i)
    {:ok, {start, List.to_tuple(program)}}
  catch
    {__MODULE__, error} -> error
  end

  def compile(_, _), do: {:error, :invalid_pattern, "expected a string pattern"}

  @spec check(t, binary) :: :ok | failure
  def check({start, states}, text) do
    if run(text, [start], states, @max_work) do
      :ok
    else
      {:error, :pattern, "value does not match the XML Schema pattern"}
    end
  catch
    {__MODULE__, error} -> error
  end

  @spec matches?(t, binary) :: boolean | failure
  def matches?(pattern, text) do
    case check(pattern, text) do
      :ok -> true
      {:error, :pattern, _} -> false
      error -> error
    end
  end

  # Keep each branch in reverse order for the backwards compiler.
  defp expression(_, {depth, _}, _) when depth > @max_depth,
    do: limit("nesting exceeds 32 levels")

  defp expression(input, state, branches) do
    {pieces, rest} = branch(input, state, [])
    term = {:sequence, pieces}

    case rest do
      [?| | tail] -> expression(tail, state, [term | branches])
      _ when branches == [] -> {term, rest}
      _ -> {{:choice, [term | branches]}, rest}
    end
  end

  defp branch([], _, acc), do: {acc, []}
  defp branch([c | _] = rest, _, acc) when c in [?|, ?)], do: {acc, rest}

  defp branch(input, {_, mode} = state, acc) do
    {atom, rest} = atom(input, state)
    {piece, rest} = quantify(atom, rest, mode)
    branch(rest, state, [piece | acc])
  end

  defp nest({depth, mode}), do: {depth + 1, mode}

  defp atom([?( | rest], state) do
    case expression(rest, nest(state), []) do
      {expr, [?) | tail]} -> {expr, tail}
      _ -> invalid("unclosed group")
    end
  end

  defp atom([?[ | rest], state), do: character(class(rest, nest(state)))
  defp atom([?\\ | rest], {_, mode}), do: character(escape(rest, mode))
  defp atom([?. | rest], _), do: character({:dot, rest})
  defp atom([c | _], _) when c in ~c"?*+{}]", do: invalid("unexpected metacharacter")
  defp atom([c | rest], _), do: character({c, rest})

  defp character({test, rest}), do: {{:char, test, cost(test)}, rest}

  defp quantify(atom, [?* | rest], _), do: {{:repeat, atom, 0, :many}, rest}
  defp quantify(atom, [?+ | rest], _), do: {{:repeat, atom, 1, :many}, rest}
  defp quantify(atom, [?? | rest], _), do: {{:repeat, atom, 0, 1}, rest}

  # Some historical schemas omit the lower bound. Parse the shorthand as
  # {0,n} so all the usual count and expansion limits still apply.
  defp quantify(atom, [?{, ?,, c | tail], :legacy) when c in ?0..?9,
    do: quantify(atom, [?{, ?0, ?,, c | tail], :standard)

  defp quantify(atom, [?{ | rest], _) do
    {min, rest} = count(rest)

    case rest do
      [?} | tail] ->
        {{:repeat, atom, min, min}, tail}

      [?,, ?} | tail] ->
        {{:repeat, atom, min, :many}, tail}

      [?, | tail] ->
        case count(tail) do
          {max, [?} | rest]} when max >= min -> {{:repeat, atom, min, max}, rest}
          _ -> invalid("invalid repetition range")
        end

      _ ->
        invalid("invalid repetition")
    end
  end

  defp quantify(atom, rest, _), do: {atom, rest}

  defp count([c | _] = chars) when c in ?0..?9, do: digits(chars, 0)
  defp count(_), do: invalid("missing repetition count")

  defp digits(_, n) when n > @max_size, do: limit("repetition count exceeds 4096")
  defp digits([c | rest], n) when c in ?0..?9, do: digits(rest, n * 10 + c - ?0)
  defp digits(rest, n), do: {n, rest}

  defp class(_, {depth, _}) when depth > @max_depth, do: limit("nesting exceeds 32 levels")
  defp class([?^ | rest], state), do: members(rest, state, true, [])
  defp class(rest, state), do: members(rest, state, false, [])

  defp members([], _, _, _), do: invalid("unclosed character class")
  defp members([?] | _], _, _, []), do: invalid("empty character class")
  defp members([?] | rest], _, neg, tests), do: {{:set, neg, tests}, rest}

  defp members([?-, ?[ | rest], state, neg, [_ | _] = tests) do
    case class(rest, nest(state)) do
      {excluded, [?] | tail]} -> {{:subtract, {:set, neg, tests}, excluded}, tail}
      _ -> invalid("subtraction must end a character class")
    end
  end

  # A literal dash may end the positive group just before subtraction.
  defp members([?-, ?-, ?[ | rest], state, neg, tests),
    do: members([?-, ?[ | rest], state, neg, [?- | tests])

  defp members([?-, ?] | rest], _, neg, tests), do: {{:set, neg, [?- | tests]}, rest}
  defp members([?- | rest], state, neg, []), do: members(rest, state, neg, [?-])

  defp members(input, {_, mode} = state, neg, tests) do
    case member(input, mode) do
      {first, [?-, c | _] = tail} when c in [?], ?[] ->
        members(tail, state, neg, [first | tests])

      {first, [?-, ?-, ?[ | _] = tail} ->
        members(tail, state, neg, [first | tests])

      {first, [?- | rest]} ->
        range(first, rest, state, neg, tests)

      {test, rest} ->
        members(rest, state, neg, [test | tests])
    end
  end

  defp range(first, rest, {_, mode} = state, neg, tests) do
    case member(rest, mode) do
      {last, tail} when is_integer(first) and is_integer(last) and last >= first ->
        after_range(tail, state, neg, [{:range, first, last} | tests])

      _ ->
        invalid("invalid character range")
    end
  end

  # Some historical patterns use a literal dash between two explicit ranges
  # such as [a-c-1-4]. Preserve normal subtraction and trailing dash syntax.
  defp after_range([?-, c | tail], {_, :legacy} = state, neg, tests)
       when c not in [?[, ?], ?-] do
    case member([c | tail], :legacy) do
      {first, [?- | rest]} -> range(first, rest, state, neg, [?- | tests])
      _ -> invalid("expected a range after the hyphen")
    end
  end

  defp after_range(tail, state, neg, tests), do: members(tail, state, neg, tests)

  defp member([?\\ | rest], mode), do: escape(rest, mode)
  defp member([c | rest], _) when c not in [?-, ?[, ?]], do: {c, rest}
  defp member(_, _), do: invalid("invalid character class member")

  defp escape([?n | rest], _), do: {?\n, rest}
  defp escape([?r | rest], _), do: {?\r, rest}
  defp escape([?t | rest], _), do: {?\t, rest}
  defp escape([c | rest], _) when c in ~c"\\|.?*+(){}-[]^", do: {c, rest}
  defp escape([c | rest], :legacy) when c in ~c"dD", do: {{:legacy, c == ?D, "Nd"}, rest}
  defp escape([c | rest], :legacy) when c in ~c"wW", do: {{:legacy, c == ?W, :word}, rest}
  defp escape([c | rest], _) when c in ~c"sSiIcCdDwW", do: {{:escape, c}, rest}

  defp escape([c, ?{ | rest], mode) when c in [?p, ?P] do
    case Enum.split_while(rest, &(&1 != ?})) do
      {name, [?} | tail]} -> {property(List.to_string(name), c == ?P, mode), tail}
      _ -> invalid("unclosed Unicode property")
    end
  end

  defp escape(_, _), do: invalid("unrecognized XML Schema escape")

  defp property(name, neg, :legacy) when name in @categories, do: {:legacy, neg, name}
  defp property(name, neg, _) when name in @categories, do: {:property, neg, name}

  defp property("Is" <> name, neg, _) do
    case Blocks.ranges(name) do
      [] -> invalid("unknown Unicode block")
      [{lo, hi}] when not neg -> {:range, lo, hi}
      ranges -> {:set, neg, Enum.map(ranges, fn {lo, hi} -> {:range, lo, hi} end)}
    end
  end

  defp property(_, _, _), do: invalid("unknown Unicode general category")

  defp cost({:subtract, a, b}), do: cost(a) + cost(b)
  defp cost({:set, _, tests}), do: Enum.sum_by(tests, &cost/1)
  defp cost(_), do: 1

  # Account for empty groups too. Nested bounded repeats must be checked
  # before expansion even if their final automaton would have no transitions.
  defp size_of({:char, _, cost}), do: cost
  defp size_of({:sequence, terms}), do: max(1, Enum.sum_by(terms, &size_of/1))
  defp size_of({:choice, terms}), do: length(terms) - 1 + Enum.sum_by(terms, &size_of/1)
  defp size_of({:repeat, atom, min, :many}), do: size_of(atom) * (min + 1) + 1
  defp size_of({:repeat, atom, min, max}), do: max(1, size_of(atom) * max + max - min)

  # Each fragment points to the start of its continuation. For a loop we
  # reserve a fork first, then wire the body back to it.
  defp emit({:char, test, cost}, next, states), do: add({:char, test, next, cost}, states)

  defp emit({:sequence, terms}, next, states) do
    Enum.reduce(terms, {next, states}, fn term, {id, acc} -> emit(term, id, acc) end)
  end

  defp emit({:choice, [term | rest]}, next, states) do
    Enum.reduce(rest, emit(term, next, states), fn branch, {prev, acc} ->
      {id, acc} = emit(branch, next, acc)
      add({:fork, id, prev}, acc)
    end)
  end

  defp emit({:repeat, atom, min, :many}, next, states) do
    id = map_size(states)
    {body, states} = emit(atom, id, Map.put(states, id, :pending))
    copies(atom, min, id, Map.put(states, id, {:fork, body, next}))
  end

  defp emit({:repeat, atom, min, max}, next, states) do
    {id, states} =
      Enum.reduce(1..(max - min)//1, {next, states}, fn _, {prev, acc} ->
        {id, acc} = emit(atom, prev, acc)
        add({:fork, id, next}, acc)
      end)

    copies(atom, min, id, states)
  end

  defp copies(atom, n, next, states) do
    Enum.reduce(1..n//1, {next, states}, fn _, {id, acc} -> emit(atom, id, acc) end)
  end

  defp add(state, states) do
    id = map_size(states)
    {id, Map.put(states, id, state)}
  end

  # Expand each reachable state once per input position. Mark forks before
  # following them so even a loop over a nullable expression terminates.
  defp run(_, [], _, _), do: false

  defp run(<<c::utf8, rest::binary>>, active, states, left) do
    {next, left} = step(active, c, states, %{}, [], left)
    run(rest, next, states, left)
  end

  defp run("", active, states, left), do: step(active, :end, states, %{}, [], left) == :accept
  defp run(_, _, _, _), do: false

  defp step([], _, _, _, next, left), do: {next, left}

  defp step([id | rest], c, states, seen, next, left) when is_map_key(seen, id),
    do: step(rest, c, states, seen, next, left)

  defp step([id | rest], c, states, seen, next, left) do
    seen = Map.put(seen, id, true)

    case elem(states, id) do
      :accept when c == :end ->
        :accept

      :accept ->
        step(rest, c, states, seen, next, left)

      {:fork, a, b} ->
        step([a, b | rest], c, states, seen, next, charge(left, 1))

      {:char, _, _, _} when c == :end ->
        step(rest, c, states, seen, next, left)

      {:char, test, dest, cost} ->
        left = charge(left, cost)
        next = if accepts?(test, c), do: [dest | next], else: next
        step(rest, c, states, seen, next, left)
    end
  end

  defp charge(left, cost) when left >= cost, do: left - cost
  defp charge(_, _), do: limit("match exceeds 2000000 work units")

  defp accepts?(:dot, c), do: c not in [?\n, ?\r]
  defp accepts?({:range, a, b}, c), do: a <= c and c <= b
  defp accepts?({:set, neg, tests}, c), do: Enum.any?(tests, &accepts?(&1, c)) != neg
  defp accepts?({:subtract, a, b}, c), do: accepts?(a, c) and not accepts?(b, c)
  defp accepts?({:legacy, neg, category}, c), do: Legacy.matches?(category, c) != neg
  defp accepts?({:property, neg, category}, c), do: category?(category, c) != neg
  defp accepts?({:escape, k}, c) when k in ~c"SICDW", do: not accepts?({:escape, k + 32}, c)
  defp accepts?({:escape, ?s}, c), do: c in [?\s, ?\r, ?\n, ?\t]
  defp accepts?({:escape, ?i}, c), do: Names.initial?(c)
  defp accepts?({:escape, ?c}, c), do: Names.character?(c)
  defp accepts?({:escape, ?d}, c) when c < 128, do: c in ?0..?9
  defp accepts?({:escape, ?d}, c), do: Regex.match?(~r/\p{Nd}/u, <<c::utf8>>)
  defp accepts?({:escape, ?w}, c), do: Regex.match?(~r/[\p{L}\p{M}\p{N}\p{S}]/u, <<c::utf8>>)
  defp accepts?(literal, c), do: literal == c

  # Keep the compiled schema free of runtime-specific regex references.
  # Literal Unicode property checks are compiled into this module instead.
  for category <- @categories do
    source = "\\p{" <> category <> "}"

    defp category?(unquote(category), c),
      do: Regex.match?(sigil_r(<<unquote(source)>>, [?u]), <<c::utf8>>)
  end

  defp invalid(message), do: throw({__MODULE__, {:error, :invalid_pattern, message}})
  defp limit(message), do: throw({__MODULE__, {:error, :limit_exceeded, message}})
end
