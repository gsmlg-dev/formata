defmodule Formata.XML.XSLT.NamespaceAlias do
  @moduledoc false
  import Formata.XML.XSLT, only: [fail: 2, fail: 3]

  @xml "http://www.w3.org/XML/1998/namespace"

  # Includes share a rank. Visit high import precedence first so that a
  # conflict in a shadowed group cannot override the effective declaration.
  def compile(groups) do
    for {rank, _, nodes} <- Enum.reverse(groups),
        %{tag: "namespace-alias"} = node <- nodes,
        reduce: %{} do
      aliases ->
        unless node.children == [] and (node.forward or map_size(node.attrs) == 2) do
          fail(:invalid_stylesheet, "expected an empty xsl:namespace-alias with two prefixes")
        end

        {_, source} = binding(node, "stylesheet-prefix")
        {prefix, result} = binding(node, "result-prefix")

        case Map.fetch(aliases, source) do
          :error ->
            Map.put(aliases, source, {rank, result, prefix})

          {:ok, {^rank, other, _}} when other != result ->
            fail(:invalid_stylesheet, "conflicting namespace aliases at one import precedence", %{
              namespace: source
            })

          _ ->
            aliases
        end
    end
  end

  defp binding(node, attr) do
    raw = node.attrs[attr] || fail(:invalid_stylesheet, "missing #{attr} on xsl:namespace-alias")
    prefix = if raw != "#default", do: raw

    case Map.fetch(node.scope, prefix) do
      {:ok, uri} -> {prefix, uri}
      :error -> fail(:unbound_prefix, "unbound namespace alias prefix", %{prefix: raw})
    end
  end

  # Alias only literal result names and namespace nodes, once. The stylesheet
  # scope remains authoritative for expressions, match tests and computed names.
  def apply(node, aliases) when map_size(aliases) == 0, do: node

  def apply(node, aliases) do
    literal = for {name, value} <- node.literal, do: {rename(name, aliases), value}

    ns =
      Enum.reduce(node.ns, node.ns, fn {prefix, uri}, ns ->
        case Map.fetch(aliases, uri) do
          :error -> ns
          {:ok, {_, @xml, _}} -> Map.delete(ns, prefix)
          {:ok, {_, target, _}} -> Map.put(ns, prefix, target)
        end
      end)

    %{node | name: rename(node.name, aliases), literal: literal, ns: ns}
  end

  # Preserve lexical prefixes where possible. XML reserves the xml prefix
  # exclusively for its own namespace. Result.attribute/3 repairs collisions.
  defp rename(name, aliases) do
    case Map.fetch(aliases, name.uri) do
      :error -> name
      {:ok, {_, @xml, _}} -> %{name | uri: @xml, prefix: "xml"}
      {:ok, {_, uri, prefix}} when name.uri == @xml -> %{name | uri: uri, prefix: prefix}
      {:ok, {_, uri, _}} -> %{name | uri: uri}
    end
  end
end
