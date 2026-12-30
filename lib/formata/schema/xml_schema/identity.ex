defmodule Formata.Schema.XMLSchema.Identity do
  @moduledoc false

  alias Formata.Schema.XMLSchema.{IdentityPath, IDs, Node}
  import IdentityPath, only: [charge: 4, fail: 4, fail: 5]

  # Keys, uniqueness constraints and references share one symbol space
  # across the entire schema, including declarations on local elements.
  def compile(nodes, target, registry) do
    {rules, {registry, cost}} =
      Enum.map_reduce(nodes, {registry, 0}, fn node, {registry, cost} ->
        {rule, size} = constraint(node, target)

        if Map.has_key?(registry, rule.name),
          do:
            Node.fail(node, :duplicate_declaration, "duplicate identity constraint", %{
              name: rule.name
            })

        {rule, {Map.put(registry, rule.name, rule), cost + size}}
      end)

    {rules, registry, cost}
  end

  defp constraint(%{tag: kind} = node, target) when kind in ~w(key unique keyref) do
    Node.allow(node, if(kind == "keyref", do: ["name", "refer"], else: ["name"]))
    name = {target, Node.name(node)}
    refer = if kind == "keyref", do: Node.qname(node, Node.get!(node, "refer"))

    case Node.children(node) do
      [%{tag: "selector"} = selector, first | rest] ->
        {selector, size} = IdentityPath.compile(selector)

        {fields, size} =
          Enum.map_reduce([first | rest], 1 + size, fn
            %{tag: "field"} = child, size ->
              {expr, cost} = IdentityPath.compile(child)
              {expr, size + cost}

            child, _ ->
              invalid(child)
          end)

        {%{
           name: name,
           kind: kind,
           refer: refer,
           path: node.path,
           selector: selector,
           fields: fields
         }, size}

      _ ->
        invalid(node)
    end
  end

  defp constraint(node, _), do: Node.unsupported(node)

  defp invalid(node) do
    Node.fail(
      node,
      :invalid_identity_constraint,
      "expected a selector followed by at least one field"
    )
  end

  # Resolve references only after all documents and forward declarations
  # have been compiled. The validator needs the expanded name, not a copy.
  def check(registry) do
    Enum.each(registry, fn
      {_, %{kind: "keyref"} = rule} ->
        case Map.get(registry, rule.refer) do
          nil ->
            Node.fail(rule, :unresolved_reference, "unknown identity constraint", %{
              name: rule.refer
            })

          %{kind: "keyref"} ->
            Node.fail(
              rule,
              :invalid_identity_constraint,
              "keyref must refer to a key or unique constraint"
            )

          target when length(target.fields) != length(rule.fields) ->
            Node.fail(
              rule,
              :invalid_identity_constraint,
              "keyref and referenced key have different field counts"
            )

          _ ->
            :ok
        end

      _ ->
        :ok
    end)
  end

  # The validator supplies simple values in Simple.parse/2's value space,
  # including defaults. Keep these private to an individual validation.
  # processContents="skip" does not contribute identity information.
  def skipped(_element, _path, remaining), do: {remaining, nil}

  def project(decl, name, path, attrs, value, children, remaining) do
    nillable = Map.get(decl, :nillable, false)
    children = Enum.reject(children, &is_nil/1)
    {inherited, remaining} = inherit(children, path, decl, remaining)

    node = %{
      name: name,
      path: path,
      schema_path: decl.path,
      attrs: attrs,
      value: value,
      nillable: nillable,
      children: Enum.map(children, &Map.delete(&1, :tables))
    }

    # Local definitions take precedence over ambiguous inherited bindings.
    # Evaluate all definitions before references regardless of source order.
    {definitions, references} =
      Enum.split_with(Map.get(decl, :constraints, []), &(&1.kind != "keyref"))

    {tables, remaining} =
      Enum.reduce(definitions, {inherited, remaining}, fn rule, {tables, remaining} ->
        {local, remaining} = rows(rule, node, %{}, remaining, &insert/5)
        entries = Map.merge(Map.get(tables, rule.name, %{}), local)
        {Map.put(tables, rule.name, entries), remaining}
      end)

    remaining =
      Enum.reduce(references, remaining, fn rule, remaining ->
        table = Map.get(tables, rule.refer, %{})
        {_, remaining} = rows(rule, node, table, remaining, &reference/5)
        remaining
      end)

    {remaining, Map.put(node, :tables, tables)}
  end

  # XSD 1.0 §3.11.5. Child keys are visible to enclosing scopes only
  # where they identify a single node. A repeated key across siblings
  # does not violate either sibling's local constraint. It becomes
  # unavailable to keyrefs in their parent, even for three or more hits.
  defp inherit([], _, _, remaining), do: {%{}, remaining}
  defp inherit([only], _, _, remaining), do: {only.tables, remaining}

  defp inherit(children, path, decl, remaining) do
    {tables, remaining} =
      Enum.reduce(children, {%{}, remaining}, fn child, {tables, remaining} ->
        Enum.reduce(child.tables, {tables, remaining}, fn {name, values}, {tables, budget} ->
          budget = charge(budget, map_size(values) + 1, path, decl)
          table = Map.get(tables, name, %{})
          merged = Map.merge(table, values, fn _, _, _ -> :ambiguous end)
          {Map.put(tables, name, merged), budget}
        end)
      end)

    entries =
      Map.new(tables, fn {name, values} ->
        {name, Map.reject(values, fn {_, owner} -> owner == :ambiguous end)}
      end)

    {entries, remaining}
  end

  defp rows(rule, owner, table, remaining, action) do
    {targets, remaining} = IdentityPath.select(rule.selector, owner, remaining)

    Enum.reduce(targets, {table, remaining}, fn node, {table, budget} ->
      {values, budget} =
        Enum.map_reduce(rule.fields, budget, fn expr, budget ->
          {field, budget} = IdentityPath.field(expr, node, budget)
          value = field_value(field, node, rule, expr)
          # Hashing a composite tuple traverses each value, even if many
          # fields refer to the same binary or list. Account for that work.
          cost = div(:erlang.external_size(value), 256)
          {value, charge(budget, cost, node.path, expr)}
        end)

      cond do
        :missing not in values ->
          action.(table, values, rule, node, budget)

        rule.kind == "key" ->
          fail(node.path, rule, :missing_key, "required key field is absent", %{name: rule.name})

        true ->
          {table, budget}
      end
    end)
  end

  defp field_value(:missing, _, _, _), do: :missing
  defp field_value({:nilled, _}, _, _, _), do: :missing
  defp field_value({:untyped, _}, _, _, _), do: :missing

  defp field_value({:complex, _}, node, _, expr),
    do: fail(node.path, expr, :invalid_identity_field, "identity field requires simple content")

  defp field_value({_, true}, node, %{kind: "key"}, expr),
    do: fail(node.path, expr, :nillable_key, "key field refers to a nillable element")

  defp field_value({value, _}, _, _, _), do: IDs.equality_key(value)

  defp insert(table, values, rule, node, budget) do
    case Map.fetch(table, values) do
      :error ->
        {Map.put(table, values, node.path), budget}

      {:ok, original} ->
        code = if rule.kind == "key", do: :duplicate_key, else: :duplicate_unique

        fail(node.path, rule, code, "duplicate #{rule.kind} value", %{
          name: rule.name,
          first_path: original
        })
    end
  end

  defp reference(table, values, rule, node, budget) do
    if not Map.has_key?(table, values),
      do:
        fail(node.path, rule, :unresolved_keyref, "keyref does not match a key in scope", %{
          name: rule.name,
          refer: rule.refer
        })

    {table, budget}
  end
end
