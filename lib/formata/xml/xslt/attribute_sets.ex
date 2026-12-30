defmodule Formata.XML.XSLT.AttributeSets do
  @moduledoc false

  alias Formata.XML.XPath.Budget
  alias Formata.XML.XSLT.{Expression, Result}
  import Formata.XML.XSLT, only: [fail: 2, fail: 3]

  def names(top) do
    for %{tag: "attribute-set"} = node <- top, into: MapSet.new(), do: name(node)
  end

  defp name(node) do
    raw = node.attrs["name"] || fail(:invalid_stylesheet, "missing attribute set name")
    Expression.key(raw, node.scope)
  end

  def uses(node, ctx) do
    list = if node.tag == :literal, do: node.uses, else: node.attrs["use-attribute-sets"]

    for raw <- String.split(list || "", [" ", "\t", "\r", "\n"], trim: true) do
      key = Expression.key(raw, node.scope)

      unless MapSet.member?(ctx.attribute_sets, key),
        do: fail(:invalid_stylesheet, "unknown attribute set", %{name: key})

      key
    end
  end

  # Preserve increasing import precedence and stylesheet order. Result.attribute
  # replaces earlier attributes by expanded name, including same-rank ties.
  # Keep references symbolic to avoid expanding diamonds during compilation.
  def compile(top, ctx, body) do
    entries =
      for %{tag: "attribute-set"} = node <- top do
        unless node.forward or Map.keys(node.attrs) -- ~w(name use-attribute-sets) == [],
          do: fail(:unsupported_feature, "unsupported attribute on xsl:attribute-set")

        unless Enum.all?(node.children, &match?(%{tag: "attribute"}, &1)),
          do: fail(:invalid_stylesheet, "xsl:attribute-set requires xsl:attribute children")

        {name(node), {uses(node, ctx), body.(node.children, ctx)}}
      end

    sets = Enum.group_by(entries, &elem(&1, 0), &elem(&1, 1))
    Enum.reduce(Map.keys(sets), MapSet.new(), &visit(&1, sets, MapSet.new(), &2))
    sets
  end

  defp visit(key, sets, stack, done) do
    cond do
      MapSet.member?(done, key) ->
        done

      MapSet.member?(stack, key) ->
        fail(:attribute_set_cycle, "circular attribute set", %{name: key})

      true ->
        stack = MapSet.put(stack, key)

        done =
          Enum.reduce(Map.fetch!(sets, key), done, fn {uses, _}, done ->
            Enum.reduce(uses, done, &visit(&1, sets, stack, &2))
          end)

        MapSet.put(done, key)
    end
  end

  def emit([], _, state, _), do: state

  def emit(names, ctx, state, run) do
    # Preserve the caller's source node and position, but not its lexical
    # bindings. Each attribute is evaluated in the declaration's scope.
    Result.limit(state, :max_template_depth, ctx.depth + 1)
    ctx = %{ctx | variables: state.globals, depth: ctx.depth + 1}

    Enum.reduce(names, state, fn key, state ->
      Enum.reduce(Map.fetch!(state.program.attribute_sets, key), state, fn {uses, attrs}, state ->
        state = emit(uses, ctx, Budget.charge(state), run)
        run.(attrs, ctx, state)
      end)
    end)
  end
end
