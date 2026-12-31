defmodule Formata.XML.XPath.Context do
  @moduledoc """
  An immutable index for repeated XPath queries on a single XML tree.

  Build with `Formata.XML.XPath.prepare/2` and use as the first argument
  to `Formata.XML.xpath/3`. A context retains the source tree.
  Each query has independent bindings and results. Drop the context when the tree is no longer needed.
  """
  @fields [:index, :id, :ids, :limits, :max_text_size, :namespace_nodes]
  @enforce_keys @fields
  @derive {Inspect, only: [:namespace_nodes]}
  defstruct @fields

  @opaque t :: %__MODULE__{
            index: tuple(),
            id: non_neg_integer(),
            ids: map(),
            limits: map(),
            max_text_size: non_neg_integer(),
            namespace_nodes: boolean()
          }
end
