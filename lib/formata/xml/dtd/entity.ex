defmodule Formata.XML.DTD.Entity do
  @moduledoc false

  alias Formata.XML.DTD.Limits
  alias Formata.XML.{Markup, References}

  @predefined %{"lt" => ?<, "amp" => ?&, "gt" => ?>, "apos" => ?', "quot" => ?"}

  # XML 1.0 §4.5. Convert character references at declaration time. Named
  # references remain literal until the replacement is read in context.
  def declare(dtd, %{name: name, value: raw, value_offset: pos}) do
    value = raw |> Markup.normalize_lines() |> replacement("")

    case @predefined do
      %{^name => cp} ->
        valid =
          case value do
            "&#" <> ref -> References.reference("#" <> ref) == {cp, ""}
            <<^cp>> when name not in ["lt", "amp"] -> true
            _ -> false
          end

        if not valid, do: Limits.fail(:syntax, "invalid predefined entity declaration", pos)
        dtd

      _ ->
        %{dtd | entities: Map.put_new(dtd.entities, name, value)}
    end
  end

  defp replacement(raw, acc) do
    case :binary.match(raw, "&#") do
      :nomatch ->
        <<acc::binary, raw::binary>>

      {at, _} ->
        <<part::binary-size(^at), ?&, ref::binary>> = raw
        # The DTD grammar has already checked every numeric reference.
        {cp, rest} = References.reference(ref)
        replacement(rest, <<acc::binary, part::binary, cp::utf8>>)
    end
  end

  def enter(dtd, name, offset) do
    value = Map.get(dtd.entities, name)
    if is_nil(value), do: Limits.fail(:unknown_entity, "undeclared XML entity", offset)
    if name in dtd.active, do: Limits.fail(:recursive_entity, "recursive XML entity", offset)

    Limits.check(dtd.limits, :max_entity_depth, length(dtd.active) + 1, offset)
    Limits.check(dtd.limits, :max_entity_expansions, dtd.expansions + 1, offset)
    dtd = debit(dtd, byte_size(value), offset)
    {value, %{dtd | active: [name | dtd.active], expansions: dtd.expansions + 1}}
  end

  def leave(dtd), do: %{dtd | active: tl(dtd.active)}

  # Charge replacement input before processing it, even for empty expansions,
  # markup, repeated defaults and expanded values that normalize to less text.
  def debit(dtd, size, offset) do
    bytes = dtd.bytes + size
    Limits.check(dtd.limits, :max_entity_bytes, bytes, offset)
    %{dtd | bytes: bytes}
  end
end
