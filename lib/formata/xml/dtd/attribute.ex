defmodule Formata.XML.DTD.Attribute do
  @moduledoc false

  alias Formata.XML.DTD.{Entity, Limits}
  alias Formata.XML.References

  # Resolve defaults in declaration order, including those for unused elements.
  # This also enforces the declaration-before-use rule for attribute defaults.
  def declare(dtd, %{element: tag, name: name, type: type} = decl) do
    {default, dtd} =
      case decl.default do
        {_, raw} -> decode(raw, dtd, decl.value_offset, type)
        _ -> {nil, dtd}
      end

    {types, defaults} = Map.get(dtd.attributes, tag, {%{}, []})

    if Map.has_key?(types, name) do
      dtd
    else
      defaults = if is_nil(default), do: defaults, else: [{name, default} | defaults]
      entry = {Map.put(types, name, type), defaults}
      %{dtd | attributes: Map.put(dtd.attributes, tag, entry)}
    end
  end

  # Match lexical names before namespace expansion. Namespace declarations
  # from the DTD can supply bindings for the element itself.
  def resolve(dtd, tag, attrs) do
    {types, defaults} = Map.get(dtd.attributes, tag, {%{}, []})

    {explicit, dtd} =
      Enum.map_reduce(attrs, dtd, fn {name, raw, offset}, acc ->
        {value, acc} = decode(raw, acc, offset, Map.get(types, name, :cdata))
        {{name, value}, acc}
      end)

    if defaults == [] do
      {explicit, dtd}
    else
      seen = MapSet.new(explicit, &elem(&1, 0))

      {added, _, dtd} =
        Enum.reduce(defaults, {[], length(explicit), dtd}, fn {name, value} = pair,
                                                              {added, n, acc} = state ->
          if MapSet.member?(seen, name) do
            state
          else
            Limits.check(acc.limits, :max_attributes, n + 1, 0)
            acc = Entity.debit(acc, byte_size(name) + byte_size(value), 0)
            {[pair | added], n + 1, acc}
          end
        end)

      {explicit ++ added, dtd}
    end
  end

  defp decode(raw, dtd, offset, type) do
    mode = if dtd.active == [], do: :dtd_attribute, else: :entity_attribute
    {pieces, dtd} = expand(raw, dtd, offset, mode, [], nil)

    value =
      case pieces do
        [one] -> one
        _ -> pieces |> Enum.reverse() |> IO.iodata_to_binary()
      end

    {normalize(value, type), dtd}
  end

  # A replacement cannot close the surrounding quote or introduce markup.
  defp expand(raw, dtd, base, mode, acc, origin) do
    case References.next(raw, mode) do
      {:ok, value} ->
        {[value | acc], dtd}

      {:error, code, message, pos} ->
        Limits.fail(code, message, origin || base + pos)

      {:entity, before, name, after_ref, pos} ->
        at = origin || base + pos
        {text, dtd} = Entity.enter(dtd, name, at)
        {acc, dtd} = expand(text, dtd, 0, :entity_attribute, [before | acc], at)
        next = base + byte_size(raw) - byte_size(after_ref)
        expand(after_ref, Entity.leave(dtd), next, mode, acc, origin)
    end
  end

  defp normalize(value, :cdata), do: value
  defp normalize(value, _), do: collapse(value, "", false)

  # Only U+0020 is collapsed. Explicit character references to TAB, CR or
  # LF survive normalization of non-CDATA attributes (XML §3.3.3).
  defp collapse("", acc, _), do: acc
  defp collapse(<<" ", rest::binary>>, acc, _), do: collapse(rest, acc, acc != "")
  defp collapse(<<c, rest::binary>>, acc, true), do: collapse(rest, <<acc::binary, 32, c>>, false)
  defp collapse(<<c, rest::binary>>, acc, false), do: collapse(rest, <<acc::binary, c>>, false)
end
