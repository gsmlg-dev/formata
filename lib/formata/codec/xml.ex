defmodule Formata.Codec.XML do
  @moduledoc """
  XML 1.0 (UTF-8) adapter. Decoding returns a `Formata.XML.Document`.
  Encoding accepts a document or a root element. See `Formata.XML` for the
  supported XML profile, per-call limits, and explicit projections.
  """
  @behaviour Formata.Codec

  @impl true
  def format, do: :xml

  @impl true
  defdelegate decode(input, opts \\ []), to: Formata.XML

  @impl true
  defdelegate encode(value, opts \\ []), to: Formata.XML
end
