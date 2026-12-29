defmodule Formata.XML.Namespaces do
  @moduledoc false

  alias Formata.XML.{Attribute, Name, Syntax}

  @xml "http://www.w3.org/XML/1998/namespace"
  @xmlns "http://www.w3.org/2000/xmlns/"

  @type scope :: %{optional(binary | nil) => binary}

  @spec initial() :: scope
  def initial, do: %{"xml" => @xml}

  # XML 1.0 can be read with relative bindings. Canonical XML requires
  # absolute namespace names, except for a reset of the default namespace.
  def absolute_or_empty?(""), do: true

  def absolute_or_empty?(uri) when is_binary(uri),
    do: Regex.match?(~r/\A[A-Za-z][A-Za-z0-9+.-]*:/, uri)

  def absolute_or_empty?(_), do: false

  # A declaration applies to the entire start tag, even when it comes after
  # the name that uses it. Keep local declarations separate from the scope
  # passed down to children so sibling bindings are independent.
  @spec resolve(binary, [{binary, binary}], scope) ::
          {:ok, Name.t(), [Attribute.t()], scope, scope} | {:error, atom, binary}
  def resolve(raw_name, raw_attrs, inherited) do
    {declarations, attrs} = Enum.reduce(raw_attrs, {%{}, []}, &collect/2)
    scope = Map.merge(inherited, declarations)
    scope = if scope[nil] == "", do: Map.delete(scope, nil), else: scope
    name = expand(qname(raw_name), scope, :element)

    # Compare local names first. Hashing {uri, local} on every attribute
    # would repeatedly scan a potentially long URI inherited from an ancestor.
    {attributes, _seen} =
      Enum.reduce(attrs, {[], :gb_sets.empty()}, fn {qname, value}, {acc, seen} ->
        name = expand(qname, scope, :attribute)
        key = {name.local, name.uri}

        if :gb_sets.is_member(key, seen) do
          fail(:duplicate_attribute, "duplicate XML attribute with the same expanded name")
        end

        {[%Attribute{name: name, value: value} | acc], :gb_sets.insert(key, seen)}
      end)

    {:ok, name, attributes, declarations, scope}
  catch
    {__MODULE__, code, message} -> {:error, code, message}
  end

  defp collect({raw, value}, {declarations, attrs}) do
    case qname(raw) do
      {nil, "xmlns"} -> {declare(declarations, nil, value), attrs}
      {"xmlns", prefix} -> {declare(declarations, prefix, value), attrs}
      name -> {declarations, [{name, value} | attrs]}
    end
  end

  defp declare(declarations, prefix, uri) do
    cond do
      Map.has_key?(declarations, prefix) ->
        fail(:duplicate_attribute, "duplicate XML namespace declaration")

      prefix == "xmlns" or uri == @xmlns ->
        fail(:invalid_namespace, "the xmlns prefix and namespace are reserved")

      (prefix == "xml" and uri != @xml) or (prefix != "xml" and uri == @xml) ->
        fail(:invalid_namespace, "the xml prefix must be bound exclusively to its reserved URI")

      prefix != nil and uri == "" ->
        fail(:invalid_namespace, "a prefixed namespace declaration cannot be empty in XML 1.0")

      String.contains?(uri, [" ", "\t", "\n", "\r"]) ->
        fail(:invalid_namespace, "XML namespace names cannot contain whitespace")

      true ->
        Map.put(declarations, prefix, uri)
    end
  end

  defp qname(raw) do
    {prefix, local} =
      case :binary.split(raw, ":") do
        [local] -> {nil, local}
        [prefix, local] -> {prefix, local}
      end

    if (is_nil(prefix) or Syntax.valid_ncname?(prefix)) and Syntax.valid_ncname?(local) do
      {prefix, local}
    else
      fail(:invalid_name, "invalid qualified XML name")
    end
  end

  defp expand({nil, local}, scope, :element), do: %Name{local: local, uri: scope[nil]}
  defp expand({nil, local}, _scope, :attribute), do: %Name{local: local}

  defp expand({"xmlns", _}, _scope, :element),
    do: fail(:invalid_namespace, "element names cannot have the xmlns prefix")

  defp expand({prefix, local}, scope, _) do
    case Map.fetch(scope, prefix) do
      {:ok, uri} -> %Name{prefix: prefix, local: local, uri: uri}
      :error -> fail(:unbound_prefix, "undeclared XML namespace prefix")
    end
  end

  defp fail(code, message), do: throw({__MODULE__, code, message})
end
