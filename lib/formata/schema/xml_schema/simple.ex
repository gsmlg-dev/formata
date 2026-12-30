defmodule Formata.Schema.XMLSchema.Simple do
  @moduledoc false

  alias Formata.Schema.XMLSchema.{Names, Node, Pattern}
  alias Formata.Schema.XMLSchema.Simple.{Calendar, Numbers}
  alias Formata.XML.Namespaces

  # Keep lexical and value-space constraints separate. Parsed values are
  # internal equality keys, never replacements for the original XML text.
  defstruct kind: :simple,
            depth: 0,
            name: nil,
            identity: nil,
            ancestors: nil,
            final: [],
            family: nil,
            fixed: MapSet.new(),
            lexical_mode: :standard,
            whitespace: :collapse,
            facets: %{},
            patterns: [],
            members: [],
            cost: 1,
            list_item?: true

  @type t :: %__MODULE__{}
  @type failure :: {:error, atom, String.t()}
  @strings ~w(string normalizedString token language Name NCName NMTOKEN ID IDREF ENTITY)
  @calendar ~w(duration date time dateTime gYear gMonth gDay gYearMonth gMonthDay)
  @lengths ~w(length minLength maxLength)
  @digits ~w(totalDigits fractionDigits)
  @bounds ~w(minExclusive minInclusive maxExclusive maxInclusive)
  @common ~w(whiteSpace pattern enumeration)

  # Repeated references count independently so a short chain of nested
  # unions cannot generate exponential evaluation work.
  @max_cost 256
  @max_bytes 64 * 1024 * 1024
  @max_items 65_536

  def builtin(name, mode) do
    with {:ok, type} <- builtin(name), do: {:ok, %{type | lexical_mode: mode}}
  end

  @spec builtin(binary) :: {:ok, t} | :error
  def builtin(name) when name in ["NMTOKENS", "IDREFS", "ENTITIES"] do
    singular = if name == "ENTITIES", do: "ENTITY", else: String.trim_trailing(name, "S")
    {:ok, item} = builtin(singular)
    {:ok, list} = list(item)
    {:ok, %{list | name: name, facets: %{"minLength" => 1}}}
  end

  def builtin(name) do
    type = %__MODULE__{name: name}

    cond do
      name == "anySimpleType" ->
        {:ok, %{type | family: :any, whitespace: :preserve, list_item?: false}}

      name == "string" ->
        {:ok, %{type | family: :string, whitespace: :preserve}}

      name == "normalizedString" ->
        {:ok, %{type | family: :string, whitespace: :replace}}

      name in @strings ->
        {:ok, %{type | family: :string}}

      name == "QName" ->
        {:ok, %{type | family: :qname}}

      name == "NOTATION" ->
        {:ok, %{type | family: :notation}}

      name == "anyURI" ->
        {:ok, %{type | family: :uri}}

      name in ["hexBinary", "base64Binary"] ->
        {:ok, %{type | family: :binary}}

      name == "boolean" ->
        {:ok, %{type | family: :boolean}}

      name in @calendar ->
        {:ok, %{type | family: :calendar}}

      name in ["float", "double"] ->
        {:ok, %{type | family: :ieee}}

      name == "decimal" ->
        {:ok, %{type | family: :decimal}}

      Numbers.integer?(name) ->
        {lower, upper} = Numbers.bounds(name)
        facets = %{"fractionDigits" => 0, lower: lower, upper: upper}
        {:ok, %{type | family: :integer, facets: facets}}

      true ->
        :error
    end
  end

  # Direct NOTATION declarations require an enumeration (XSD 1.0 Part 2 §3.2.19).
  def needs_enumeration?(%{family: :notation, facets: f}), do: not Map.has_key?(f, "enumeration")
  def needs_enumeration?(%{simple: simple}), do: needs_enumeration?(simple)
  def needs_enumeration?(_), do: false

  # A list or union can refer to the primitive NOTATION as a member.
  # Its value space is bounded by the declarations, including during
  # enumeration parsing. Do not copy the schema registry into a type.
  defp member_type(type, notations) do
    if needs_enumeration?(type), do: put(type, :notations, notations), else: type
  end

  @spec list(t) :: {:ok, t} | failure
  @spec list(t, MapSet.t()) :: {:ok, t} | failure
  def list(item, notations \\ MapSet.new())

  def list(%__MODULE__{list_item?: true} = item, notations) do
    bounded(%__MODULE__{
      name: "list",
      family: :list,
      members: [member_type(item, notations)],
      cost: item.cost + 1,
      list_item?: false
    })
  end

  def list(_, _),
    do: {:error, :invalid_type, "list items must be atomic or unions of atomic types"}

  @spec union([t]) :: {:ok, t} | failure
  @spec union([t], MapSet.t()) :: {:ok, t} | failure
  def union(types, notations \\ MapSet.new()) do
    # The XSD 1.0 verdict for W3C stE053 permits xs:anySimpleType in a
    # union. A list of that union still requires *all* members to be atomic.
    if types != [] and Enum.all?(types, &is_struct(&1, __MODULE__)) do
      bounded(%__MODULE__{
        name: "union",
        family: :union,
        members: Enum.map(types, &member_type(&1, notations)),
        whitespace: :preserve,
        cost: Enum.reduce(types, 1, &(&1.cost + &2)),
        list_item?: Enum.all?(types, & &1.list_item?)
      })
    else
      {:error, :invalid_type, "union requires one or more simple types"}
    end
  end

  defp bounded(%{cost: cost}) when cost > @max_cost,
    do: {:error, :limit_exceeded, "expanded XSD simple type exceeds 256 units"}

  defp bounded(type), do: {:ok, type}

  @type facet :: {binary, binary | {binary, map, map}}
  @spec restrict(t, [facet]) :: {:ok, t} | failure
  def restrict(base, facets), do: restrict(base, facets, [], :standard)

  def restrict(%{family: :any}, _, _, _),
    do: {:error, :invalid_type, "cannot derive a restriction from xs:anySimpleType"}

  def restrict(base, facets, fixed, mode) do
    grouped = Enum.group_by(facets, &elem(&1, 0), &elem(&1, 1))

    for {name, values} <- grouped do
      unless name in (@lengths ++ @digits ++ @bounds ++ @common) do
        fail(:unsupported_facet, "unsupported XSD facet #{name}")
      end

      unless allowed?(base.family, name), do: invalid("#{name} is not allowed for #{base.name}")

      if length(values) > 1 and name not in ["pattern", "enumeration"],
        do: invalid("duplicate #{name} facet")
    end

    exclusive(grouped, ["minExclusive", "minInclusive"])
    exclusive(grouped, ["maxExclusive", "maxInclusive"])

    type =
      Enum.reduce(grouped, %{base | lexical_mode: mode}, fn {name, values}, acc ->
        facet(name, values, base, acc)
      end)

    # A fixed facet survives intermediate derivations. Compare its typed
    # value, since "01" and "+1" denote the same numeric boundary.
    for name <- base.fixed do
      if facet_value(type, name) != facet_value(base, name),
        do: invalid("cannot change a fixed #{name} facet")
    end

    # Part 2 §4.3.1.4. A length may coexist with an inherited bound,
    # including a restatement of that exact bound. Once length has been
    # established a descendant cannot introduce a new bound either.
    if type.facets["length"] do
      for key <- ~w(minLength maxLength),
          type.facets[key] != base.facets[key],
          do: invalid("cannot combine length with a new #{key} constraint")
    end

    check_combination(type.facets)
    bounded(%{type | fixed: Enum.into(fixed, base.fixed)})
  catch
    {__MODULE__, error} -> error
  end

  defp facet_value(type, "whiteSpace"), do: type.whitespace

  defp facet_value(type, name) when name in ["minInclusive", "minExclusive"],
    do: type.facets.lower

  defp facet_value(type, name) when name in ["maxInclusive", "maxExclusive"],
    do: type.facets.upper

  defp facet_value(type, name), do: type.facets[name]

  defp allowed?(:union, name), do: name in ["pattern", "enumeration"]
  defp allowed?(:boolean, name), do: name in ["whiteSpace", "pattern"]
  defp allowed?(_, name) when name in @common, do: true

  defp allowed?(family, name) when name in @lengths,
    do: family in [:string, :uri, :binary, :list, :qname, :notation]

  defp allowed?(family, name) when name in @digits, do: family in [:integer, :decimal]

  defp allowed?(family, name) when name in @bounds,
    do: family in [:integer, :decimal, :calendar, :ieee]

  defp exclusive(grouped, [a, b]) do
    if Map.has_key?(grouped, a) and Map.has_key?(grouped, b),
      do: invalid("cannot combine #{a} with #{b} in a restriction")
  end

  defp facet("whiteSpace", [value], base, type) do
    rule =
      case collapse(value) do
        "preserve" when base.whitespace == :preserve -> :preserve
        "replace" when base.whitespace in [:preserve, :replace] -> :replace
        "collapse" -> :collapse
        _ -> invalid("invalid whiteSpace restriction")
      end

    %{type | whitespace: rule}
  end

  defp facet("pattern", values, _, type) do
    if length(values) + type.cost > @max_cost, do: fail(:limit_exceeded, "too many XSD patterns")

    group =
      Enum.map(values, fn source ->
        case Pattern.compile(source, type.lexical_mode) do
          {:ok, pattern} -> pattern
          error -> throw({__MODULE__, error})
        end
      end)

    %{type | patterns: [group | type.patterns], cost: type.cost + length(group)}
  end

  defp facet("enumeration", values, base, type) do
    put(type, "enumeration", MapSet.new(values, &base_value!(base, &1, "enumeration")))
  end

  defp facet(name, [value], base, type) when name in @bounds do
    key = if name in ["minInclusive", "minExclusive"], do: :lower, else: :upper
    kind = if name in ["minInclusive", "maxInclusive"], do: :inclusive, else: :exclusive

    # An unchanged exclusive boundary need not belong to its own open interval.
    parent = base.facets[key]

    parsed =
      if kind == :exclusive and match?({_, :exclusive}, parent) do
        other = %{base | facets: Map.delete(base.facets, key)}
        candidate = base_value!(other, value, name)
        if {candidate, :exclusive} == parent, do: candidate, else: base_value!(base, value, name)
      else
        base_value!(base, value, name)
      end

    if compare(parsed, parsed) == :unordered, do: invalid("unordered #{name} boundary")
    put(type, key, {parsed, kind})
  end

  defp facet(name, [value], base, type) do
    n = facet_number(value)
    prior = base.facets[name]

    cond do
      name == "totalDigits" and n == 0 -> invalid("totalDigits must be positive")
      prior == nil -> :ok
      name == "length" and n != prior -> invalid("length differs from base length")
      name == "minLength" and n < prior -> invalid("minLength weakens its base")
      name != "minLength" and n > prior -> invalid("#{name} weakens its base")
      true -> :ok
    end

    put(type, name, n)
  end

  defp facet_number(input) do
    case Numbers.decimal(collapse(input), true) do
      {:ok, {:decimal, 1, "", ""}} -> 0
      {:ok, {:decimal, 1, digits, ""}} when byte_size(digits) <= 18 -> String.to_integer(digits)
      {:ok, {:decimal, 1, _, _}} -> fail(:limit_exceeded, "XSD facet integer exceeds 18 digits")
      _ -> invalid("expected a non-negative integer facet value")
    end
  end

  defp put(type, key, value), do: %{type | facets: Map.put(type.facets, key, value)}

  # Each enumeration can introduce its own namespace bindings. NOTATION
  # references a schema declaration. Ordinary QName values can use any URI.
  defp base_value!(%{family: :notation} = base, {raw, node, registry}, "enumeration") do
    name = Node.qname(node, collapse(raw))

    unless Map.has_key?(registry, {:notation, name}),
      do: Node.fail(node, :unresolved_reference, "unknown notation", %{name: name})

    scope =
      if node.context.adopt,
        do: Map.put_new(node.scope, nil, node.context.adopt),
        else: node.scope

    base_value!(base, raw, "enumeration", scope)
  end

  defp base_value!(base, {raw, node, _}, name), do: base_value!(base, raw, name, node.scope)
  defp base_value!(base, raw, name), do: base_value!(base, raw, name, Namespaces.initial())

  defp base_value!(base, raw, name, scope) do
    case parse(base, raw, scope) do
      {:ok, key} -> key
      {:error, :limit_exceeded, _} = error -> throw({__MODULE__, error})
      _ -> invalid("#{name} is outside the base value space")
    end
  end

  defp check_combination(f) do
    if f["fractionDigits"] != nil and f["totalDigits"] != nil and
         f["fractionDigits"] > f["totalDigits"],
       do: invalid("fractionDigits exceeds totalDigits")

    if f["minLength"] != nil and f["maxLength"] != nil and f["minLength"] > f["maxLength"],
      do: invalid("minLength exceeds maxLength")

    if f["length"] != nil, do: check_length(f, f["length"], :invalid_facet)

    if f[:lower] && f[:upper] do
      {x, min_kind} = f.lower
      {y, max_kind} = f.upper

      case compare(x, y) do
        :lt -> :ok
        :eq when min_kind == :inclusive and max_kind == :inclusive -> :ok
        _ -> invalid("inconsistent XSD range bounds")
      end
    end
  end

  @spec parse(t, binary) :: {:ok, term} | failure
  @spec parse(t, binary, Namespaces.scope()) :: {:ok, term} | failure
  def parse(type, s, scope \\ Namespaces.initial()) when is_binary(s) do
    if (byte_size(s) + 1) * type.cost > @max_bytes,
      do: fail(:limit_exceeded, "XSD simple value exceeds the 64 MiB work budget")

    text =
      case type.whitespace do
        :preserve -> s
        :collapse -> collapse(s)
        :replace -> for <<c <- s>>, into: "", do: <<if(c in [9, 10, 13], do: 32, else: c)>>
      end

    case lexical(type, text, scope) do
      {:ok, value} ->
        Enum.each(type.patterns, &match_pattern(&1, text))
        check_facets(type, value, text)
        {:ok, value}

      :error ->
        {:error, :type, "expected an XSD #{type.name} value"}

      error ->
        error
    end
  catch
    {__MODULE__, error} -> error
  end

  # Whitespace collapse is XML-specific (NBSP is significant). Avoid a
  # list of substrings on large simple-content nodes.
  defp collapse(s), do: collapse(s, "", false)
  defp collapse("", out, _), do: out

  defp collapse(<<c, rest::binary>>, out, _) when c in [9, 10, 13, 32],
    do: collapse(rest, out, out != "")

  defp collapse(<<c, rest::binary>>, out, true), do: collapse(rest, <<out::binary, 32, c>>, false)
  defp collapse(<<c, rest::binary>>, out, false), do: collapse(rest, <<out::binary, c>>, false)

  defp match_pattern([], _),
    do: fail(:pattern, "value does not match any pattern in the restriction")

  defp match_pattern([pattern | others], text) do
    case Pattern.check(pattern, text) do
      :ok -> :ok
      {:error, :pattern, _} -> match_pattern(others, text)
      error -> throw({__MODULE__, error})
    end
  end

  defp lexical(%{family: family}, text, scope) when family in [:qname, :notation] do
    case Node.expand(text, scope) do
      {:ok, {namespace, local}} -> {:ok, {family, namespace, local}}
      :error -> :error
    end
  end

  defp lexical(%{family: :list, members: [item]}, s, scope), do: items(item, s, [], 0, scope)
  defp lexical(%{family: :union, members: members}, s, scope), do: member(members, s, scope)
  defp lexical(type, text, _), do: lexical(type, text)

  defp lexical(%{family: :integer}, s), do: Numbers.decimal(s, true)
  defp lexical(%{family: :decimal}, s), do: Numbers.decimal(s, false)
  # The first edition used --MM--. Keep the original lexical form for
  # pattern checks but normalize it for calendar parsing and comparison.
  defp lexical(
         %{name: "gMonth", lexical_mode: :legacy},
         <<"--", mm::binary-size(2), "--", zone::binary>>
       ),
       do: Calendar.parse("gMonth", "--" <> mm <> zone)

  defp lexical(%{family: :calendar, name: name}, s), do: Calendar.parse(name, s)
  defp lexical(%{family: :ieee, name: name}, s), do: Numbers.ieee(name, s)
  defp lexical(%{name: "boolean"}, s) when s in ["true", "1"], do: {:ok, true}
  defp lexical(%{name: "boolean"}, s) when s in ["false", "0"], do: {:ok, false}
  defp lexical(%{name: "boolean"}, _), do: :error
  defp lexical(%{name: "hexBinary"}, s), do: binary(Base.decode16(s, case: :mixed), :hex)

  defp lexical(%{name: "base64Binary"}, s) do
    compact = for <<c <- s>>, c != 32, into: "", do: <<c>>

    with {:ok, bytes} <- Base.decode64(compact),
         true <- Base.encode64(bytes) == compact do
      {:ok, {:base64, bytes}}
    else
      _ -> :error
    end
  end

  defp lexical(%{name: "language"}, s), do: valid(s, language?(s, 0, true))
  defp lexical(%{name: "Name"}, s), do: valid(s, Names.valid_name?(s))
  defp lexical(%{name: "NCName"}, s), do: valid(s, Names.valid_ncname?(s))
  defp lexical(%{name: "NMTOKEN"}, s), do: valid(s, Names.token?(s))

  # Keep the selected union member's identity semantics until document
  # validation. A failed union arm must never publish a binding.
  defp lexical(%{name: "ID"}, s), do: valid({:id, s}, Names.valid_ncname?(s))
  defp lexical(%{name: "ENTITY"}, s), do: valid({:entity, s}, Names.valid_ncname?(s))
  defp lexical(%{name: "IDREF"}, s), do: valid({:idref, s}, Names.valid_ncname?(s))

  defp lexical(%{name: "anyURI"}, s) do
    if byte_size(s) > 65_536, do: fail(:limit_exceeded, "XSD anyURI exceeds 65536 bytes")

    escaped =
      URI.encode(s, &(&1 in 33..126 and &1 not in [34, 60, 62, 92, 94, 96, 123, 124, 125]))

    if not Regex.match?(~r/%(?![A-Fa-f0-9]{2})/, s) and uri_reference?(:uri_string.parse(escaped)),
      do: {:ok, {:uri, s}},
      else: :error
  end

  defp lexical(%{family: f}, s) when f in [:string, :any], do: {:ok, s}

  # XSD 1.0 references RFC 2396. The OTP RFC 3986 parser also permits a
  # bare network-path prefix and an empty scheme-specific part (W3C 4048).
  defp uri_reference?(%{host: "", path: ""}), do: false
  defp uri_reference?(%{scheme: _, path: ""} = uri), do: Map.has_key?(uri, :host)
  defp uri_reference?(uri), do: is_map(uri)

  # Each language subtag has 1-8 characters. Only the first is letters-only.
  defp language?("", n, _), do: n > 0
  defp language?("-" <> rest, n, _) when n > 0, do: language?(rest, 0, false)

  defp language?(<<c, rest::binary>>, n, first?)
       when n < 8 and (c in ?a..?z or c in ?A..?Z or (not first? and c in ?0..?9)),
       do: language?(rest, n + 1, first?)

  defp language?(_, _, _), do: false

  defp valid(s, true), do: {:ok, s}
  defp valid(_, false), do: :error
  defp binary({:ok, bytes}, kind), do: {:ok, {kind, bytes}}
  defp binary(:error, _), do: :error

  defp member([], _, _), do: :error

  defp member([type | rest], s, scope) do
    case parse(type, s, scope) do
      {:error, :limit_exceeded, _} = error -> error
      {:error, _, _} -> member(rest, s, scope)
      ok -> ok
    end
  end

  defp items(_, "", acc, _, _), do: {:ok, Enum.reverse(acc)}
  defp items(_, _, _, @max_items, _), do: fail(:limit_exceeded, "XSD list exceeds 65536 items")

  defp items(type, s, acc, count, scope) do
    {head, tail} =
      case :binary.split(s, " ") do
        [a, b] -> {a, b}
        [a] -> {a, ""}
      end

    with {:ok, value} <- parse(type, head, scope),
         do: items(type, tail, [value | acc], count + 1, scope)
  end

  defp check_facets(%{facets: f}, _, _) when map_size(f) == 0, do: :ok

  defp check_facets(%{facets: f, family: family}, value, s) do
    if f[:notations] do
      {:notation, ns, local} = value
      unless MapSet.member?(f.notations, {ns, local}), do: fail(:type, "undeclared notation")
    end

    if f["enumeration"] && not MapSet.member?(f["enumeration"], value),
      do: fail(:enumeration, "value is outside the enumeration")

    # XSD 1.0 Part 2 §§4.3.1–3 makes every QName and NOTATION value
    # facet-valid for length, minLength and maxLength.
    if family not in [:qname, :notation] and (f["length"] || f["minLength"] || f["maxLength"]) do
      n =
        case family do
          :binary -> byte_size(elem(value, 1))
          :list -> length(value)
          _ -> codepoints(s, 0)
        end

      check_length(f, n, nil)
    end

    if f["totalDigits"] || f["fractionDigits"] do
      {:decimal, _, whole, fraction} = value
      digits = max(1, byte_size(whole) + byte_size(fraction))

      if f["totalDigits"] && digits > f["totalDigits"],
        do: fail(:total_digits, "too many decimal digits")

      if f["fractionDigits"] && byte_size(fraction) > f["fractionDigits"],
        do: fail(:fraction_digits, "too many fractional digits")
    end

    if f[:lower], do: check_boundary(value, f.lower, :min)
    if f[:upper], do: check_boundary(value, f.upper, :max)
  end

  defp check_length(f, n, code) do
    if f["length"] && n != f["length"], do: fail(code || :length, "incorrect length")

    if f["minLength"] && n < f["minLength"],
      do: fail(code || :min_length, "length is below minLength")

    if f["maxLength"] && n > f["maxLength"],
      do: fail(code || :max_length, "length exceeds maxLength")
  end

  defp codepoints("", n), do: n
  defp codepoints(<<_::utf8, rest::binary>>, n), do: codepoints(rest, n + 1)
  defp codepoints(_, _), do: fail(:type, "invalid UTF-8")

  defp check_boundary(value, {bound, kind}, side) do
    result = compare(value, bound)

    case {side, kind, result} do
      {:min, _, :gt} -> :ok
      {:max, _, :lt} -> :ok
      {_, :inclusive, :eq} -> :ok
      {:min, :inclusive, _} -> fail(:min_inclusive, "does not satisfy minInclusive")
      {:max, :inclusive, _} -> fail(:max_inclusive, "does not satisfy maxInclusive")
      {:min, :exclusive, _} -> fail(:min_exclusive, "does not satisfy minExclusive")
      {:max, :exclusive, _} -> fail(:max_exclusive, "does not satisfy maxExclusive")
    end
  end

  defp compare({:duration, _, _, _} = x, y), do: Calendar.compare(x, y)
  defp compare({:calendar, _, _, _, _} = x, y), do: Calendar.compare(x, y)
  defp compare(x, y), do: Numbers.compare(x, y)
  defp invalid(message), do: fail(:invalid_facet, message)
  defp fail(code, message), do: throw({__MODULE__, {:error, code, message}})
end
