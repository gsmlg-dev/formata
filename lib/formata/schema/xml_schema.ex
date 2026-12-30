defmodule Formata.Schema.XMLSchema do
  @moduledoc """
  Compile a subset of XML Schema 1.0 and validate XML trees.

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
    digit and range facets, and XML Schema patterns including class subtraction
    and Unicode block escapes such as `\\p{IsGreek}` and `\\P{IsBasicLatin}`.
  * `xs:QName` and enumerated `xs:NOTATION` values. Prefix bindings come
    from the element containing the value. Comparisons use expanded names.
    Declare notations with `xs:notation`. Identifiers are never fetched.
  * Sequences, choices, all groups, named groups, attribute groups, mixed
    content and namespace wildcards with strict, lax or skipped assessment.
  * Simple and complex content extensions, restrictions on compatible
    particles and attributes, abstract declarations, `block`, `final`,
    `xsi:nil` and derived `xsi:type`. The root needs a global declaration.
  * Transitive substitution groups for global element references. A matching
    member uses its own declaration and occupies the head's position in the
    content model, including in an `xs:all` group.
  * `xs:key`, `xs:unique` and `xs:keyref` with the XSD selector and field
    XPath subset. Prefixes use the schema's bindings. Unprefixed paths
    select names without a namespace. Predicates and functions are invalid.
  * Document-wide `xs:ID`, `xs:IDREF` and `xs:IDREFS` checks. Defaulted
    attributes participate in comparisons without changing the input.

  Entity value types and XSD 1.1 assertions remain unsupported. Particle
  restriction checks are conservative and can reject equivalent models
  with different group structures or restrictions to abstract members.

  ## Composing schemas

  Supply a one-argument `:resolver` when compiling schemas with `xs:include`,
  `xs:import` or `xs:redefine`. It receives a request map and returns `{:ok, source}`
  or `{:error, reason}`. The source may be XML text, a document or an
  element. All locations are untrusted input. Prefer a closed catalog.

      iex> root = ~s(<xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema"><xs:include schemaLocation="parts/n.xsd"/></xs:schema>)
      iex> part = ~s(<xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema"><xs:element name="n" type="xs:int"/></xs:schema>)
      iex> files = %{"catalog/parts/n.xsd" => part}
      iex> resolver = fn %{uri: uri} ->
      ...>   case Map.fetch(files, uri) do
      ...>     :error -> {:error, :unknown}
      ...>     found -> found
      ...>   end
      ...> end
      iex> {:ok, s} = Formata.Schema.xml_schema(root, base_uri: "catalog/main.xsd", resolver: resolver)
      iex> Formata.validate("<n>42</n>", s)
      :ok

  Request fields are `:kind` (`:include`, `:import` or `:redefine`),
  `:namespace` (the expected target namespace), `:base_uri` (the referring document),
  `:location` (the schema location) and `:uri` (the resolved identifier).
  Both location fields are `nil` for imports without a location. Resolve
  those by namespace. A missing namespace is represented by `nil`.

  Locations are resolved lexically against `:base_uri`. There is no
  implicit file or network access. Resolution runs once per identifier
  during compilation. The compiled schema omits the callback and ignores
  instance schema location hints.

  `xs:redefine` can replace named simple types, complex types, model groups
  and attribute groups. A type must derive from its previous definition.
  A group can refer to the previous definition once or restrict it.
  Conflicting independent redefinitions of one component are rejected.

  ## Errors and limits

  Validation returns the first error. Instance paths start at the root element.
  `[:children, i]` and `[:attributes, i]` use zero-based indexes into the
  original tree, including intervening comments and text. `schema_path` uses
  the same convention for the schema. External paths begin with
  `[:documents, identifier]`. Malformed schema XML produces a
  `:schema` error. Malformed instance XML produces a `:parse` error.

  Both operations accept the XML codec limits `:max_bytes`, `:max_depth`,
  `:max_nodes` and `:max_attributes` independently. Compile limits apply
  to the schema only. The byte budget covers all compiled documents.
  Depth, node and attribute limits apply separately to each XML tree.
  Resource limits can reject otherwise valid documents.
  """

  alias Formata.{Codec, Error, Schema}
  alias Formata.Schema.XMLSchema.{Compiler, Validator}
  alias Formata.XML.{Document, Element, Encoder, Limits, Parser}

  @type input :: binary | Document.t() | Element.t()
  @fields [backend: __MODULE__, format: :xml]

  @doc """
  Compiles an XSD for reuse with `Formata.validate/3`.

  `:resolver` and `:base_uri` control composition as described above.
  `:max_documents` (64) counts the root and each distinct document and
  effective namespace pair. `:max_components` (100,000) bounds declarations,
  content models, substitution group expansion, identity paths, facets and
  compiled pattern states. `:max_derivation_depth` (64) bounds type and
  group dependencies and substitution group affiliation chains.
  """
  @spec compile(input, keyword) :: {:ok, Schema.t()} | {:error, [Error.t(), ...]}
  def compile(source, opts \\ []) do
    with {:ok, limits} <-
           options(opts, %{
             max_components: 100_000,
             max_derivation_depth: 64,
             max_documents: 64,
             base_uri: nil,
             resolver: nil
           }),
         {:ok, root, size} <- read(source, limits, :schema),
         {:ok, compiled} <- Compiler.compile(root, size, limits, &read(&1, &2, :schema)) do
      {:ok,
       %Schema{
         kind: :xml_schema,
         backend: __MODULE__,
         dialect: :xsd_1_0,
         source: source,
         options: Keyword.delete(opts, :resolver),
         compiled: compiled
       }}
    end
  end

  @doc """
  Validates a single XML instance without inserting defaults or casting values.

  `:max_operations` (2,000,000) bounds traversal, content matching and identity checks.
  """
  @spec validate(Schema.t(), input, keyword) :: :ok | {:error, [Error.t(), ...]}
  def validate(%Schema{kind: :xml_schema, compiled: compiled}, instance, opts \\ []) do
    with {:ok, limits} <- options(opts, %{max_operations: 2_000_000}),
         {:ok, root, _size} <- read(instance, limits, :validation) do
      Validator.validate(root, compiled, limits.max_operations)
    end
  end

  defp options(opts, defaults) do
    if Keyword.keyword?(opts) and length(opts) == map_size(Map.new(opts)) do
      {specific, common} = Keyword.split(opts, Map.keys(defaults))

      specs =
        Enum.map(Map.keys(defaults), fn
          :resolver ->
            {:resolver, &is_function(&1, 1), "a single-argument resolver"}

          :base_uri ->
            {:base_uri, &(is_binary(&1) and &1 != "" and String.valid?(&1)), "a URI string"}

          key ->
            {key, &(is_integer(&1) and &1 > 0), "a positive integer"}
        end)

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
      {:ok, %Document{root: root}} -> {:ok, root, byte_size(input)}
      {:error, errors} when kind == :schema -> remap(errors, kind)
      error -> error
    end
  end

  defp read(tree, limits, kind) when is_struct(tree, Document) or is_struct(tree, Element) do
    case Encoder.encode_to_iodata(tree, limits) do
      {:ok, iodata} ->
        {:ok, if(is_struct(tree, Document), do: tree.root, else: tree), IO.iodata_length(iodata)}

      {:error, errors} ->
        remap(errors, kind)
    end
  end

  defp read(_, _, kind),
    do: Error.error(kind, :invalid_input, "expected XML text, a document or an element", @fields)

  defp remap(errors, kind) do
    {:error, Enum.map(errors, &%{&1 | kind: kind, backend: __MODULE__})}
  end
end
