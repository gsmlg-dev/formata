defmodule Formata.Schema.XMLSchema.IDs do
  @moduledoc false

  import Formata.Schema.XMLSchema.IdentityPath, only: [charge: 4, fail: 5]

  # A union or list derives from anySimpleType, even if an individual
  # member can supply an ID at validation time (XSD 1.0 §3.14.6).
  def id?(%{name: "ID"}), do: true
  def id?(%{simple: simple}), do: id?(simple)
  def id?(_), do: false

  def typed?(%{name: name}) when name in ["ID", "IDREF", "ENTITY"], do: true
  def typed?(%{members: members}), do: Enum.any?(members, &typed?/1)
  def typed?(%{simple: simple}), do: typed?(simple)
  def typed?(_), do: false

  def value?({kind, _}) when kind in [:id, :idref, :entity], do: true
  def value?(list) when is_list(list), do: Enum.any?(list, &value?/1)
  def value?(_), do: false

  # ID and IDREF derive from NCName. For xs:key and xs:keyref their
  # values compare as strings, including individual members of a list.
  def equality_key({kind, text}) when kind in [:id, :idref, :entity], do: text

  def equality_key(list) when is_list(list) do
    if value?(list), do: Enum.map(list, &equality_key/1), else: list
  end

  def equality_key(value), do: value

  # XSD 1.0 §3.3.4 and §3.15.5. Only the validation root enforces these
  # bindings. A later ID resolves every earlier reference to the same name.
  def projected(root, remaining, entities) do
    {_, pending, remaining} = visit(root, {%{}, %{}, remaining}, entities)

    if map_size(pending) > 0 do
      {_, {_, path, decl, details}} = Enum.max_by(pending, fn {_, {order, _, _, _}} -> order end)
      fail(path, decl, :unresolved_idref, "IDREF has no matching ID in this document", details)
    end

    remaining
  end

  defp visit(node, state, entities) do
    decl = %{path: node.schema_path, entities: entities}
    state = collect(node.value, node.path, decl, %{}, state)

    state =
      Enum.reduce(node.attrs, state, fn {name, value}, acc ->
        collect(value, node.path, decl, %{name: name}, acc)
      end)

    Enum.reduce(node.children, state, &visit(&1, &2, entities))
  end

  defp collect(list, path, decl, details, state) when is_list(list),
    do: Enum.reduce(list, state, &collect(&1, path, decl, details, &2))

  defp collect({:entity, text}, path, decl, details, {ids, pending, remaining}) do
    remaining = charge(remaining, 1 + div(byte_size(text), 256), path, decl)

    unless MapSet.member?(decl.entities, text),
      do:
        fail(
          path,
          decl,
          :undeclared_entity,
          "undeclared unparsed entity",
          Map.put(details, :entity, text)
        )

    {ids, pending, remaining}
  end

  defp collect({kind, text}, path, decl, details, {ids, pending, remaining})
       when kind in [:id, :idref] do
    remaining = charge(remaining, 1 + div(byte_size(text), 256), path, decl)

    case {kind, Map.fetch(ids, text)} do
      {:id, {:ok, first}} ->
        fail(
          path,
          decl,
          :duplicate_id,
          "duplicate ID in this document",
          Map.put(details, :first_path, first)
        )

      {:id, :error} ->
        {Map.put(ids, text, path), Map.delete(pending, text), remaining}

      {:idref, :error} ->
        entry = {remaining, path, decl, details}
        {ids, Map.put_new(pending, text, entry), remaining}

      {:idref, {:ok, _}} ->
        {ids, pending, remaining}
    end
  end

  defp collect(_, _, _, _, state), do: state
end
