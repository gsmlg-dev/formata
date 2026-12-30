defmodule Formata.Schema.XMLSchema.IdentityPath do
  @moduledoc false

  alias Formata.Error
  alias Formata.Schema.XMLSchema
  alias Formata.Schema.XMLSchema.{Names, Node}

  # XSD 1.0 §3.11.6. Identity expressions have different grammar and
  # context from general XPath. Each branch can descend only at its start,
  # and only a field may end in an attribute step.
  @max_bytes 4096

  def compile(node) do
    Node.allow(node, ["xpath"])
    Node.empty(node)
    source = Node.get!(node, "xpath")

    if byte_size(source) > @max_bytes,
      do: Node.fail(node, :limit_exceeded, "identity XPath exceeds 4096 bytes")

    branches = source |> :binary.split("|", [:global]) |> Enum.map(&branch(&1, node))
    cost = Enum.sum_by(branches, &(1 + length(&1)))
    {%{path: node.path, branches: Enum.uniq(branches)}, cost}
  end

  defp branch(text, node) do
    {prefix, path} =
      case Node.trim(text) do
        "." <> tail = original ->
          case Node.trim(tail) do
            "//" <> path -> {[:descendants], path}
            _ -> {[], original}
          end

        path ->
          {[], path}
      end

    steps = :binary.split(path, "/", [:global])
    last = length(steps) - 1

    suffix =
      steps
      |> Enum.with_index()
      |> Enum.map(fn {raw, index} ->
        step(Node.trim(raw), node, node.tag == "field" and index == last)
      end)
      |> Enum.reject(&(&1 == :self))

    prefix ++ suffix
  end

  defp step(".", _, _), do: :self

  defp step("@" <> test, node, true),
    do: {:attribute, name_test(Node.trim(test), node)}

  defp step(text, node, attribute?) do
    case :binary.split(text, "::") do
      [test] ->
        {:child, name_test(test, node)}

      [axis, test] ->
        case Node.trim(axis) do
          "child" -> {:child, name_test(Node.trim(test), node)}
          "attribute" when attribute? -> {:attribute, name_test(Node.trim(test), node)}
          _ -> invalid(node)
        end
    end
  end

  defp name_test("*", _), do: :any

  defp name_test(test, node) do
    # A default XML namespace never qualifies an unprefixed XPath name.
    case :binary.split(test, ":") do
      [prefix, "*"] ->
        if not Names.valid_ncname?(prefix) or not Map.has_key?(node.scope, prefix),
          do: invalid(node)

        {Map.fetch!(node.scope, prefix), :any}

      _ ->
        case Node.expand(test, Map.delete(node.scope, nil)) do
          {:ok, name} -> name
          :error -> invalid(node)
        end
    end
  end

  defp invalid(node) do
    Node.fail(node, :invalid_identity_xpath, "invalid or unbound XSD #{node.tag} XPath")
  end

  defp matches?(:any, _), do: true
  defp matches?({uri, :any}, {uri, _}), do: true
  defp matches?(name, name), do: true
  defp matches?(_, _), do: false

  # Use original tree paths for node identity. A union can select the same
  # node more than once, and two distinct nodes can have equal typed values.
  def select(expr, node, budget) do
    {nodes, budget} = evaluate(expr, node, budget, :selector)
    {Enum.sort_by(Map.values(nodes), & &1.path), budget}
  end

  def field(expr, node, budget) do
    case evaluate(expr, node, budget, :field) do
      {values, budget} when map_size(values) == 0 -> {:missing, budget}
      {values, budget} -> {hd(Map.values(values)), budget}
    end
  end

  defp evaluate(expr, node, budget, mode) do
    Enum.reduce(expr.branches, {%{}, budget}, fn branch, acc ->
      walk(branch, node, acc, mode, expr)
    end)
  end

  defp walk(steps, node, {found, budget}, mode, expr) do
    budget = charge(budget, 1, node.path, expr)

    case steps do
      [] when mode == :selector ->
        {Map.put(found, node.path, node), budget}

      [] ->
        entry = {node.value, node.nillable}
        {record(found, node.path, entry, node, expr), budget}

      [:descendants | tail] ->
        acc = walk(tail, node, {found, budget}, mode, expr)
        Enum.reduce(node.children, acc, &walk(steps, &1, &2, mode, expr))

      [{:child, test} | tail] ->
        Enum.reduce(node.children, {found, budget}, fn child, {found, budget} ->
          budget = charge(budget, 1, node.path, expr)

          if matches?(test, child.name),
            do: walk(tail, child, {found, budget}, mode, expr),
            else: {found, budget}
        end)

      [{:attribute, test}] ->
        budget = charge(budget, map_size(node.attrs), node.path, expr)

        entries =
          Enum.reduce(node.attrs, found, fn {name, value}, found ->
            if matches?(test, name) and value != :untyped do
              record(found, {node.path, name}, {value, false}, node, expr)
            else
              found
            end
          end)

        {entries, budget}
    end
  end

  defp record(found, key, entry, node, expr) do
    if map_size(found) > 0 and not Map.has_key?(found, key),
      do:
        fail(node.path, expr, :multiple_identity_fields, "identity field selected multiple nodes")

    Map.put(found, key, entry)
  end

  def charge(remaining, cost, _, _) when remaining >= cost, do: remaining - cost

  def charge(_, _, path, expr) do
    fail(path, expr, :limit_exceeded, "XSD max_operations exceeded", %{limit: :max_operations})
  end

  def fail(path, expr, code, message, details \\ %{}) do
    error =
      Error.new(:validation, code, message,
        backend: XMLSchema,
        format: :xml,
        path: path,
        schema_path: expr.path,
        details: details
      )

    throw({:invalid_instance, error})
  end
end
