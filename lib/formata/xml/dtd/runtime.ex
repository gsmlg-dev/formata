defmodule Formata.XML.DTD.Runtime do
  @moduledoc false

  alias Formata.XML.DTD.{AST, Attribute, Entity}

  defstruct [:limits, entities: %{}, attributes: %{}, active: [], expansions: 0, bytes: 0]

  def new(ast, limits) do
    Enum.reduce(ast.declarations, %__MODULE__{limits: limits}, fn
      %AST.Entity{} = decl, acc -> Entity.declare(acc, decl)
      %AST.Attribute{} = decl, acc -> Attribute.declare(acc, decl)
      %AST.Element{}, acc -> acc
    end)
  end
end
