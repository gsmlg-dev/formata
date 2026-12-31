defmodule Formata.XML do
  @moduledoc """
  Native XML 1.0 documents and ordered mixed content, with UTF-8 binary names.
  The same parser drives `decode/2` and `Formata.XML.Stream`. No external
  resources are loaded. DOCTYPE is disabled by default.

      iex> {:ok, doc} = Formata.XML.decode(~s(<p id="7">Hello <b>world</b>!</p>))
      iex> Formata.XML.attribute(doc, "id")
      "7"
      iex> Formata.XML.text(doc)
      "Hello world!"
      iex> Formata.XML.encode(doc)
      {:ok, ~s(<p id="7">Hello <b>world</b>!</p>)}

  Text and attribute values stay strings. Use `Formata.XML.Query` to select
  content by expanded name, then project values explicitly for another codec
  or schema. A binary selector matches only a name without a namespace.
  A tuple `{uri, local}` matches a name in that namespace, regardless of prefix.
  For paths, predicates, and scalar expressions see `Formata.XML.XPath`.
  For XML transformations using XSLT templates see `Formata.XML.XSLT`.
  For canonical document and subtree output see `Formata.XML.C14N`.

  ## Input encodings

  Pass the original bytes. Tree and stream parsing, XSD, XSLT and their
  XML resolvers use the same rules for each document.

  | Input | Byte order mark (BOM) | XML encoding declaration |
  | --- | --- | --- |
  | UTF-8 | Optional | Optional, defaults to UTF-8 |
  | UTF-16 | Required, selects byte order | Omitted or `UTF-16` |
  | UTF-16LE or UTF-16BE | Absent | Required, must match the byte order |
  | ISO-8859-1 or US-ASCII | Absent | Required, `ASCII` also names US-ASCII |

  Encoding names are case-insensitive. Unsupported names and conflicting
  declarations fail with `:unsupported_encoding`. Invalid or truncated
  character sequences fail with `:invalid_character`.

  The decoded tree and events contain UTF-8 strings. A declared encoding
  becomes `"UTF-8"`. An omitted encoding stays `nil`. The BOM is consumed
  once and is absent from the tree. Error offsets and the input byte limit
  count original bytes, including the BOM.

  ## Options

    * `:dtd` — `:forbid` (default) or `:internal` when parsing. See
      `Formata.XML.DTD` for the supported declarations and expansion limits.
    * `:max_bytes` — input or serialized output bytes (default 16 MiB).
    * `:max_depth` — maximum element depth (root 0, default 128).
    * `:max_nodes` — total elements, text, comments, processing instructions
      and CDATA sections (default 100,000).
    * `:max_attributes` — attributes per element, including namespace
      declarations (default 256).

  XML end-of-line and attribute normalization apply. The AST preserves
  element order, CDATA boundaries and comments, not original quoting,
  entity spelling, empty-tag style or whitespace outside the document element.
  """

  alias Formata.XML.{Document, Element, Encoder, Limits, Mapping, Parser, Query}
  @type errors :: [Formata.Error.t(), ...]

  @doc "Decodes one complete document."
  @spec decode(binary, keyword) :: {:ok, Document.t()} | {:error, errors}
  def decode(input, opts \\ []) when is_binary(input) and is_list(opts) do
    with {:ok, limits} <- Limits.parse(opts), do: Parser.decode(input, limits)
  end

  @doc "Serializes expanded XML to UTF-8, omitting the document type declaration."
  @spec encode(term, keyword) :: {:ok, binary} | {:error, errors}
  def encode(value, opts \\ []) do
    with {:ok, iodata} <- encode_to_iodata(value, opts), do: {:ok, IO.iodata_to_binary(iodata)}
  end

  @doc "Serializes a document or standalone root element without flattening the output."
  @spec encode_to_iodata(term, keyword) :: {:ok, iodata} | {:error, errors}
  def encode_to_iodata(value, opts \\ []) when is_list(opts) do
    with {:ok, limits} <- Limits.parse(opts), do: Encoder.encode_to_iodata(value, limits)
  end

  @doc "Produces canonical XML 1.0 bytes. See `Formata.XML.C14N` for modes and subtree selection."
  @spec canonicalize(term, keyword) :: {:ok, binary} | {:error, errors}
  defdelegate canonicalize(source, opts \\ []), to: Formata.XML.C14N

  @doc "Produces canonical XML 1.0 as iodata. See `Formata.XML.C14N`."
  @spec canonicalize_to_iodata(term, keyword) :: {:ok, iodata} | {:error, errors}
  defdelegate canonicalize_to_iodata(source, opts \\ []), to: Formata.XML.C14N

  @doc "Projects a document into the reversible JSON representation in Formata.XML.Mapping."
  @spec to_map(term, keyword) :: {:ok, map} | {:error, errors}
  defdelegate to_map(document, opts \\ []), to: Mapping

  @doc "Reconstructs a document from the representation in Formata.XML.Mapping."
  @spec from_map(term, keyword) :: {:ok, Document.t()} | {:error, errors}
  defdelegate from_map(map, opts \\ []), to: Mapping

  @doc "Evaluates a string or compiled XPath query. See `Formata.XML.XPath.evaluate/3`."
  @spec xpath(Formata.XML.XPath.source(), binary | Formata.XML.XPath.t(), keyword) ::
          {:ok, Formata.XML.XPath.result()} | {:error, errors}
  defdelegate xpath(source, expression, opts \\ []), to: Formata.XML.XPath, as: :evaluate

  @doc "Transforms XML with a stylesheet or compiled program. See `Formata.XML.XSLT.transform/3`."
  @spec transform(
          Formata.XML.XSLT.input(),
          Formata.XML.XSLT.input() | Formata.XML.XSLT.t(),
          keyword
        ) ::
          {:ok, binary} | {:error, errors}
  defdelegate transform(source, stylesheet, opts \\ []), to: Formata.XML.XSLT

  @doc "Returns direct child elements matching an expanded name."
  @spec children(Query.source(), Query.selector()) :: [Element.t()]
  defdelegate children(source, selector), to: Query

  @doc "Returns a matching attribute's value, or nil."
  @spec attribute(Query.source(), Query.selector()) :: String.t() | nil
  defdelegate attribute(source, selector), to: Query

  @doc "Returns the first matching child's text, or nil."
  @spec child_text(Query.source(), Query.selector()) :: String.t() | nil
  defdelegate child_text(source, selector), to: Query

  @doc "Returns all descendant character data in document order."
  @spec text(Query.source()) :: String.t()
  defdelegate text(source), to: Query
end
