defmodule Formata.Schema.XMLSchema do
  @moduledoc """
  Compile a self-contained subset of XML Schema 1.0 and validate XML trees.

  Both inputs may be UTF-8 XML, a `Formata.XML.Document` or a standalone
  `Formata.XML.Element`. Names are compared by namespace URI and local name.
  The validator never fetches schemas or modifies the instance.

      iex> xsd = ~s(<xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema"><xs:element name="n" type="xs:int"/></xs:schema>)
      iex> {:ok, schema} = Formata.Schema.xml_schema(xsd)
      iex> Formata.validate("<n>42</n>", schema)
      :ok
      iex> {:error, [error]} = Formata.validate("<n>abc</n>", schema)
      iex> {error.kind, error.path, error.schema_path}
      {:validation, [], [:children, 0]}

  ## Supported vocabulary

  * Local and global declarations, named or anonymous types, forward and
    recursive element references, qualified and unqualified names.
  * Simple restrictions, lists, unions, enumeration, length, whitespace,
    digit and range facets, and XML Schema patterns including class subtraction.
  * Ordered sequences, choices, all groups, repetition, mixed content,
    simple and complex content extension, attributes, fixed and default values.
  * `xsi:nil` and a subset of `xsi:type` covering the declared type, named
    extensions and concrete types on `xs:anyType`. Schema location hints
    never replace the compiled schema.

  Unsupported components such as external references, wildcards, identity
  constraints, substitution groups, complex type restrictions and XSD 1.1
  assertions fail compilation. QName, NOTATION, ID/IDREF and entity value
  types and Unicode block escapes in patterns are outside this subset.

  ## Errors and limits

  Validation returns the first error. Instance paths start at the root element.
  `[:children, i]` and `[:attributes, i]` use zero-based indexes into the
  original tree, including intervening comments and text. `schema_path` uses
  the same convention for the schema. Malformed schema XML produces a
  `:schema` error. Malformed instance XML produces a `:parse` error.

  Both operations accept the XML codec limits `:max_bytes`, `:max_depth`,
  `:max_nodes` and `:max_attributes` independently. Compile limits apply
  to the schema only. Resource limits can reject otherwise valid documents.
  """

  alias Formata.{Codec, Error, Schema}
  alias Formata.Schema.XMLSchema.{Compiler, Validator}
  alias Formata.XML.{Document, Element, Encoder, Limits, Parser}

  @type input :: binary | Document.t() | Element.t()
  @fields [backend: __MODULE__, format: :xml]

  @doc """
  Compiles an XSD for reuse with `Formata.validate/3`.

  `:max_components` (100,000) bounds compiled declarations and content
  models, facets and compiled pattern states. `:max_derivation_depth` (64) bounds type dependencies.
  """
  @spec compile(input, keyword) :: {:ok, Schema.t()} | {:error, [Error.t(), ...]}
  def compile(source, opts \\ []) do
    with {:ok, limits} <- options(opts, %{max_components: 100_000, max_derivation_depth: 64}),
         {:ok, root} <- read(source, limits, :schema),
         {:ok, compiled} <- Compiler.compile(root, limits) do
      {:ok,
       %Schema{
         kind: :xml_schema,
         backend: __MODULE__,
         dialect: :xsd_1_0,
         source: source,
         options: opts,
         compiled: compiled
       }}
    end
  end

  @doc """
  Validates a single XML instance without inserting defaults or casting values.

  `:max_operations` (2,000,000) bounds traversal and content model matching.
  """
  @spec validate(Schema.t(), input, keyword) :: :ok | {:error, [Error.t(), ...]}
  def validate(%Schema{kind: :xml_schema, compiled: compiled}, instance, opts \\ []) do
    with {:ok, limits} <- options(opts, %{max_operations: 2_000_000}),
         {:ok, root} <- read(instance, limits, :validation) do
      Validator.validate(root, compiled, limits.max_operations)
    end
  end

  defp options(opts, defaults) do
    if Keyword.keyword?(opts) and length(opts) == map_size(Map.new(opts)) do
      {specific, common} = Keyword.split(opts, Map.keys(defaults))

      specs =
        for key <- Map.keys(defaults),
            do: {key, &(is_integer(&1) and &1 > 0), "a positive integer"}

      with :ok <- Codec.check_options(specific, specs, @fields),
           {:ok, xml} <- Limits.parse(common) do
        {:ok, xml |> Map.merge(defaults) |> Map.merge(Map.new(specific))}
      end
    else
      Error.error(
        :unsupported,
        :invalid_option,
        "expected a keyword list with unique keys",
        @fields
      )
    end
  end

  defp read(input, limits, kind) when is_binary(input) do
    case Parser.decode(input, limits) do
      {:ok, %Document{root: root}} -> {:ok, root}
      {:error, errors} when kind == :schema -> remap(errors, kind)
      error -> error
    end
  end

  defp read(tree, limits, kind) when is_struct(tree, Document) or is_struct(tree, Element) do
    case Encoder.encode_to_iodata(tree, limits) do
      {:ok, _} -> {:ok, if(is_struct(tree, Document), do: tree.root, else: tree)}
      {:error, errors} -> remap(errors, kind)
    end
  end

  defp read(_, _, kind),
    do: Error.error(kind, :invalid_input, "expected XML text, a document or an element", @fields)

  defp remap(errors, kind) do
    {:error, Enum.map(errors, &%{&1 | kind: kind, backend: __MODULE__})}
  end
end
