defmodule Formata.XML.DTD do
  @moduledoc """
  XML 1.0 document type declarations with an internal subset.

  Use `parse/2` for a standalone declaration. For a document, pass
  `dtd: :internal` to `Formata.XML.decode/2`. The parser returns the
  declaration in `document.doctype`. `Formata.XML.Stream` emits the same
  AST in a `{:doctype, ast}` event before the document element.

      iex> alias Formata.XML
      iex> decl = "<!DOCTYPE r [<!ENTITY label 'Elixir'><!ATTLIST r lang CDATA 'en'>]>"
      iex> {:ok, ast} = XML.DTD.parse(decl)
      iex> {:ok, doc} = XML.decode(decl <> "<r>&label;</r>", dtd: :internal)
      iex> doc.doctype == ast
      true
      iex> XML.encode(doc)
      {:ok, ~s(<r lang="en">Elixir</r>)}

  Internal general entities may contain text or balanced XML content.
  Attribute defaults and tokenized values are processed before namespace
  resolution. The first declaration of each entity and each attribute on
  a given element determines its behavior. Content models are available
  for inspection. DTD validity constraints are outside this parser.

  External identifiers, parameter entities, notation declarations and
  conditional sections are unsupported. No DTD resolver is called. The
  regular XML encoder, canonicalizer and data mapping operate on expanded
  content and omit the document type declaration.

  ## Per-document limits

  Each limit accepts a non-negative integer. An explicit zero forbids
  using the corresponding resource. These options alone never enable DTDs.

  | Option | Default | Counts |
  | --- | ---: | --- |
  | `:max_dtd_bytes` | 262,144 | UTF-8 bytes of the entire declaration |
  | `:max_dtd_declarations` | 1,024 | Elements, entities and individual attribute definitions |
  | `:max_dtd_depth` | 32 | Nested content model groups |
  | `:max_entity_depth` | 16 | Simultaneously active user-defined entities |
  | `:max_entity_expansions` | 10,000 | User-defined references, including empty and nested ones |
  | `:max_entity_bytes` | 1,048,576 | UTF-8 replacement bytes plus inserted default names and values |

  Expanding an attribute default charges its references once when declared.
  Each insertion charges the normalized name and value separately. The XML
  node, depth and attribute limits still apply to the resulting content.
  """

  alias Formata.XML.{Limits, Parser}

  @doc """
  Parses exactly one UTF-8 `<!DOCTYPE ...>` declaration, including delimiters.
  This explicit operation enables internal DTD processing. The options are
  the XML and DTD limits. Use the document decoder for other input encodings.
  """
  @spec parse(binary(), keyword()) ::
          {:ok, Formata.XML.DTD.AST.t()} | {:error, Formata.XML.errors()}
  def parse(input, opts \\ []) when is_binary(input) and is_list(opts) do
    with {:ok, limits} <- Limits.parse([{:dtd, :internal} | opts]) do
      Parser.parse_doctype(input, limits)
    end
  end
end
