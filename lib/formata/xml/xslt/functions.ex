defmodule Formata.XML.XSLT.Functions do
  @moduledoc false

  alias Formata.XML.XPath.{Budget, Evaluator, Values}
  alias Formata.XML.XSLT.Expression

  @xsl "http://www.w3.org/1999/XSL/Transform"

  # Availability and the parser must agree on the same function library.
  def arity("current"), do: 0..0
  def arity("key"), do: 2..2
  def arity("document"), do: 1..2
  def arity("generate-id"), do: 0..1
  def arity("format-number"), do: 2..3

  def arity(name)
      when name in ~w(system-property function-available element-available unparsed-entity-uri),
      do: 1..1

  def arity(name), do: Values.arity(name)

  # XSLT 1.0 section 15 counts instructions, not declarations or auxiliaries
  # such as xsl:sort, xsl:when and xsl:with-param.
  @instructions ~w(apply-templates apply-imports call-template element attribute text
                   processing-instruction comment copy value-of number for-each if choose
                   variable copy-of message fallback)

  def call(name, scope, [arg], context, budget) do
    {text, budget} = Evaluator.eval({:call, "string", [arg]}, context, budget)
    result = evaluate(name, text, scope)
    {result, if(is_binary(result), do: Budget.string(budget, result), else: budget)}
  end

  # The XML parser rejects DTDs, so there are no unparsed entity declarations.
  # The argument is still evaluated and consumes the shared operation budget.
  defp evaluate("unparsed-entity-uri", _, _), do: ""

  defp evaluate("system-property", text, scope) do
    case Expression.key(text, scope) do
      {@xsl, "version"} -> 1.0
      {@xsl, "vendor"} -> "Formata"
      {@xsl, "vendor-url"} -> "https://github.com/gsmlg-dev/formata"
      _ -> ""
    end
  end

  defp evaluate("function-available", text, scope) do
    {uri, local} = Expression.key(text, scope)
    is_nil(uri) and arity(local) != :unknown
  end

  defp evaluate("element-available", text, scope) do
    # XSLT 1.0 erratum E7 applies the default namespace to element names.
    name = Expression.name(text, :element, nil, scope)
    name.uri == @xsl and name.local in @instructions
  end
end
