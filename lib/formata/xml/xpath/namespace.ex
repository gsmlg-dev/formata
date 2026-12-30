defmodule Formata.XML.XPath.Namespace do
  @moduledoc """
  An in-scope namespace selected by XPath. The default prefix is the empty
  string. The string-value of this node is its namespace URI.
  """
  @enforce_keys [:prefix, :uri]
  defstruct [:prefix, :uri]
  @type t :: %__MODULE__{prefix: String.t(), uri: String.t()}
end
