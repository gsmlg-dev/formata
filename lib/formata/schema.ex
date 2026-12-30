defmodule Formata.Schema do
  @moduledoc """
  Schema creation, checking, and compiled-schema metadata.

  Formata supports three independent schema systems.

    * `:native` - `Formata.NativeSchema` definitions (Elixir data). See
      `Formata.Schema.Native`.
    * `:json_schema` - JSON Schema documents (Draft 7 or Draft 2020-12),
      compiled and validated by `Formata.JSONSchema`. See
      `Formata.Schema.JSONSchema`.
    * `:xml_schema` - XML Schema 1.0 documents compiled and
      validated by `Formata.Schema.XMLSchema`.

  Validation never converts between schema systems. Explicit native wire
  export and conservative import are available through
  `Formata.Schema.Native.to_json_schema/2` and `from_json_schema/2`.

  ## Compiling

      iex> {:ok, schema} = Formata.Schema.compile(:native, %{name: {:required, :string}})
      iex> schema.kind
      :native

      iex> {:ok, schema} = Formata.Schema.compile(:json_schema, %{"type" => "integer"})
      iex> {schema.kind, schema.dialect}
      {:json_schema, :draft2020_12}

  A compiled `%Formata.Schema{}` is an immutable value: compile once, then pass
  it to `Formata.validate/3` as often as needed. Native schemas also support
  `Formata.cast/3`.

  ## Fields

    * `:kind` - `:native`, `:json_schema` or `:xml_schema`
    * `:dialect` - `:draft7` or `:draft2020_12` for JSON Schema, `:xsd_1_0` for XML Schema,
      `nil` for native
    * `:backend` - the module implementing validation
    * `:compiled` - the backend representation
    * `:source` - the definition/document as given
    * `:options` - the compile options
    * `:plans` - precomputed native execution plans (internal)
  """

  alias Formata.Error

  @type kind :: :native | :json_schema | :xml_schema
  @type dialect :: :draft7 | :draft2020_12 | :xsd_1_0

  @type t :: %__MODULE__{
          kind: kind,
          dialect: dialect | nil,
          backend: module,
          compiled: term,
          source: term,
          options: keyword,
          plans: map | nil
        }

  @enforce_keys [:kind, :backend, :compiled, :source]
  defstruct [:kind, :dialect, :backend, :compiled, :source, options: [], plans: nil]

  @doc """
  Compiles a schema of the given kind.

  See `Formata.Schema.Native.compile/2`, `Formata.Schema.JSONSchema.compile/2`
  and `Formata.Schema.XMLSchema.compile/2`
  for the options of each kind.
  """
  @spec compile(kind, term, keyword) :: {:ok, t} | {:error, [Error.t(), ...]}
  def compile(kind, definition, opts \\ [])
  def compile(:native, definition, opts), do: Formata.Schema.Native.compile(definition, opts)

  def compile(:json_schema, document, opts),
    do: Formata.Schema.JSONSchema.compile(document, opts)

  def compile(:xml_schema, document, opts), do: Formata.Schema.XMLSchema.compile(document, opts)

  def compile(kind, _definition, _opts) do
    Error.error(:unsupported, :unknown_schema_kind, "unknown schema kind #{inspect(kind)}",
      details: %{kind: kind, supported: [:native, :json_schema, :xml_schema]}
    )
  end

  @doc """
  Checks a schema definition without keeping the compiled result.

  Returns `:ok` or `{:error, errors}` with `:schema` errors. Checking the
  definition is separate from validating data.

      iex> Formata.Schema.check(:native, %{age: :integer})
      :ok

      iex> {:error, [%Formata.Error{kind: :schema}]} = Formata.Schema.check(:native, %{age: :intger})
  """
  @spec check(kind, term, keyword) :: :ok | {:error, [Error.t(), ...]}
  def check(kind, definition, opts \\ []) do
    with {:ok, _schema} <- compile(kind, definition, opts), do: :ok
  end

  @doc "Shortcut for `compile(:native, definition, opts)`."
  @spec native(term, keyword) :: {:ok, t} | {:error, [Error.t(), ...]}
  def native(definition, opts \\ []), do: compile(:native, definition, opts)

  @doc "Shortcut for `compile(:json_schema, document, opts)`."
  @spec json_schema(map | boolean, keyword) :: {:ok, t} | {:error, [Error.t(), ...]}
  def json_schema(document, opts \\ []), do: compile(:json_schema, document, opts)

  @doc """
  Infers an editable XSD 1.0 document from one or more XML samples.
  See `Formata.Schema.XMLInference` for options and inference rules.
  """
  @spec infer_xml_schema(Formata.Schema.XMLInference.input(), keyword) ::
          {:ok, Formata.XML.Document.t()} | {:error, Formata.Schema.XMLInference.errors()}
  defdelegate infer_xml_schema(source, opts \\ []), to: Formata.Schema.XMLInference, as: :infer

  @doc "Shortcut for `compile(:xml_schema, document, opts)`."
  @spec xml_schema(Formata.Schema.XMLSchema.input(), keyword) ::
          {:ok, t} | {:error, [Error.t(), ...]}
  def xml_schema(document, opts \\ []), do: compile(:xml_schema, document, opts)
end
