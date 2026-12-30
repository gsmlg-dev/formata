defmodule Formata.Schema.XMLSchema.Derivation do
  @moduledoc false

  alias Formata.Schema.XMLSchema.{Compiler, Node, Simple, Wildcard}

  @xsd "http://www.w3.org/2001/XMLSchema"
  @parents %{
    "normalizedString" => "string",
    "token" => "normalizedString",
    "language" => "token",
    "Name" => "token",
    "NMTOKEN" => "token",
    "NCName" => "Name",
    "ID" => "NCName",
    "IDREF" => "NCName",
    "integer" => "decimal",
    "nonPositiveInteger" => "integer",
    "negativeInteger" => "nonPositiveInteger",
    "long" => "integer",
    "int" => "long",
    "short" => "int",
    "byte" => "short",
    "nonNegativeInteger" => "integer",
    "positiveInteger" => "nonNegativeInteger",
    "unsignedLong" => "nonNegativeInteger",
    "unsignedInt" => "unsignedLong",
    "unsignedShort" => "unsignedInt",
    "unsignedByte" => "unsignedShort",
    "anySimpleType" => "anyType"
  }

  # Retain only the chain of type identities and derivation methods, never
  # a nested copy of the base type or the compiler's document registry.
  def derive(type, base, method) do
    Map.put(type, :ancestors, [{identity(base), method} | ancestors(base)])
  end

  def permit!(base, method, node) do
    if method in Map.get(base, :final, []),
      do: invalid(node, "derivation forbidden by final")
  end

  def compatible?(type, base, blocked) do
    target = identity(base)

    identity(type) == target or
      Enum.reduce_while(ancestors(type), false, fn {ancestor, method}, _ ->
        cond do
          method in blocked -> {:halt, false}
          ancestor == target -> {:halt, true}
          true -> {:cont, false}
        end
      end)
  end

  defp identity(%{identity: id}) when not is_nil(id), do: id
  defp identity(%{kind: :any}), do: {@xsd, "anyType"}
  defp identity(%{name: name}), do: {@xsd, name}

  defp ancestors(%{ancestors: chain}) when is_list(chain), do: chain
  defp ancestors(%{kind: :any}), do: []
  defp ancestors(%{name: name}), do: builtin_parents(name)

  defp builtin_parents("anyType"), do: []

  defp builtin_parents(name) do
    parent = Map.get(@parents, name, "anySimpleType")
    [{{@xsd, parent}, "restriction"} | builtin_parents(parent)]
  end

  # Resolve element references after all globals have been compiled. This
  # also covers forward references and recursive element declarations.
  def check(_, _, %{kind: :any}, _), do: :ok

  def check(node, type, base, cache) do
    unless Wildcard.restricts?(type.wildcard, base.wildcard),
      do: invalid(node, "attribute wildcard widens the base")

    Enum.each(type.attrs, fn {key, a} ->
      case base.attrs[key] do
        nil ->
          unless a.use == "prohibited" or Wildcard.allows?(base.wildcard, key),
            do: invalid(a, "attribute is not permitted by the base")

        original ->
          if original.use == "required" and a.use != "required",
            do: invalid(a, "restriction drops a required attribute")

          unless a.use == "prohibited" or
                   (original.use != "prohibited" and compatible?(a.type, original.type, []) and
                      fixed?(a.constraint, original.constraint, original.type)),
                 do: invalid(a, "incompatible attribute restriction")
      end
    end)

    cond do
      type.simple != nil -> :ok
      type.mixed and not base.mixed -> invalid(node, "restriction adds mixed content")
      type.model == nil and (base.model == nil or base.model.nullable) -> :ok
      type.model == nil or base.model == nil -> invalid(node, "incompatible content restriction")
      particle?(normalize(type.model), normalize(base.model), cache) -> :ok
      true -> invalid(node, "content model does not restrict the base model")
    end
  end

  defp fixed?({:fixed, a}, {:fixed, b}, type) do
    case type do
      %{kind: :simple} ->
        Simple.parse(type, a) == Simple.parse(type, b)

      %{simple: simple} when not is_nil(simple) ->
        Simple.parse(simple, a) == Simple.parse(simple, b)

      _ ->
        a == b
    end
  end

  defp fixed?(_, {:fixed, _}, _), do: false
  defp fixed?(_, _, _), do: true

  # XSD 1.0 §3.9.6. Grouping introduced by extension must not prevent
  # comparison with a flat restriction. Keep repetition boundaries intact.
  defp normalize(%{members: children} = group) do
    members =
      Enum.flat_map(children, fn child ->
        case normalize(child) do
          %{kind: kind, declared_min: 1, max: 1, members: nested}
          when kind == group.kind and kind in ["sequence", "choice"] ->
            nested

          particle ->
            [particle]
        end
      end)

    case members do
      [only] when group.declared_min == 1 and group.max == 1 -> only
      _ -> %{group | members: members}
    end
  end

  defp normalize(leaf), do: leaf

  defp range?(p, base),
    do:
      p.declared_min >= base.declared_min and
        (base.max == :unbounded or (p.max != :unbounded and p.max <= base.max))

  defp particle?(%{kind: :wildcard} = p, %{kind: :wildcard} = b, _),
    do: range?(p, b) and Wildcard.restricts?(p.decl, b.decl)

  defp particle?(%{kind: :element} = p, %{kind: :wildcard} = b, _),
    do: range?(p, b) and Wildcard.allows?(b.decl, p.decl.name)

  defp particle?(%{kind: :element} = p, %{kind: :element} = b, cache) do
    a = resolve(p.decl, cache)
    base = resolve(b.decl, cache)
    type = Compiler.resolve(base.type, cache)

    a.name == base.name and range?(p, b) and (base.nillable or not a.nillable) and
      fixed?(a.constraint, base.constraint, type) and base.block -- a.block == [] and
      a.constraints -- base.constraints == [] and
      compatible?(Compiler.resolve(a.type, cache), type, ["extension", "list", "union"])
  end

  defp particle?(%{kind: :element} = p, %{members: _} = b, cache),
    do: particle?(%{kind: b.kind, members: [p], declared_min: 1, max: 1}, b, cache)

  defp particle?(%{members: children} = p, %{kind: :wildcard} = b, cache) do
    {min, max} = effective(p)

    range?(%{declared_min: min, max: max}, b) and
      Enum.all?(children, &particle?(&1, %{b | declared_min: 0, max: :unbounded}, cache))
  end

  defp particle?(%{kind: kind} = p, %{kind: "all"} = b, cache) when kind in ["sequence", "all"] do
    range?(p, b) and Enum.all?(p.members, &(&1.kind == :element)) and
      unordered(p.members, Map.new(b.members, &{&1.decl.name, &1}), cache)
  end

  defp particle?(%{kind: kind} = p, %{kind: kind} = b, cache)
       when kind in ["sequence", "choice"] do
    range?(p, b) and ordered(p.members, b.members, kind, cache)
  end

  defp particle?(%{kind: "sequence"} = p, %{kind: "choice"} = b, cache) do
    count = length(p.members)
    min = p.declared_min * count
    max = if p.max == :unbounded, do: :unbounded, else: p.max * count

    if count * length(b.members) > 100_000,
      do: Node.fail(p, :limit_exceeded, "XSD restriction comparison limit exceeded")

    range?(%{declared_min: min, max: max}, b) and
      Enum.all?(p.members, fn part ->
        Enum.any?(b.members, &particle?(part, &1, cache))
      end)
  end

  defp particle?(_, _, _), do: false

  defp resolve(%{ref: true, name: name}, cache), do: Map.fetch!(cache, {:element, name})
  defp resolve(decl, _), do: decl

  defp unordered([], left, _), do: Enum.all?(left, fn {_, p} -> p.nullable end)

  defp unordered([p | tail], left, cache) do
    case Map.pop(left, p.decl.name) do
      {nil, _} -> false
      {b, left} -> particle?(p, b, cache) and unordered(tail, left, cache)
    end
  end

  defp ordered([], rest, kind, _), do: kind == "choice" or Enum.all?(rest, & &1.nullable)
  defp ordered(_, [], _, _), do: false

  defp ordered([p | tail] = items, [b | rest], kind, cache) do
    cond do
      particle?(p, b, cache) -> ordered(tail, rest, kind, cache)
      kind == "choice" or b.nullable -> ordered(items, rest, kind, cache)
      true -> false
    end
  end

  defp effective(%{members: [first | tail]} = p) do
    {lo, hi} =
      Enum.reduce(tail, effective(first), fn child, {lo, hi} ->
        {min, max} = effective(child)

        cond do
          p.kind == "choice" -> {min(lo, min), max(hi, max)}
          hi == :unbounded or max == :unbounded -> {lo + min, :unbounded}
          true -> {lo + min, hi + max}
        end
      end)

    {lo * p.declared_min,
     if(hi == :unbounded or p.max == :unbounded, do: :unbounded, else: hi * p.max)}
  end

  defp effective(%{members: []}), do: {0, 0}
  defp effective(p), do: {p.declared_min, p.max}
  defp invalid(node, message), do: Node.fail(node, :invalid_derivation, message)
end
