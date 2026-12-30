defmodule Formata.Schema.XMLInference do
  @moduledoc """
  Infers one XML Schema 1.0 document from a sample or a nonempty list of samples.

  Supply XML binaries, documents or standalone elements with a common expanded
  root name. Each operation builds an XSD tree, compiles it and validates every
  sample. No files, schema location hints or external resources are loaded.

      iex> samples = ["<stock><qty>2</qty></stock>", "<stock><qty>4</qty><unit>kg</unit></stock>"]
      iex> {:ok, schema} = Formata.Schema.XMLInference.compile(samples)
      iex> Formata.validate("<stock><qty>9</qty></stock>", schema)
      :ok

  Names are grouped by path, namespace and local name. The schema covers
  the root namespace and unqualified names. Acyclic sibling orders become
  sequences. Conflicting orders become all groups for singletons or repeating
  choices for interleaved repetitions. Review these broader models before
  using them as a data contract.

  ## Options

    * `:types` — `:infer` (default) infers conservative XSD scalar types.
      Use `:string` to keep all scalar fields as strings.
    * `:max_samples` — maximum number of inputs (default 256).
    * `:max_bytes` and `:max_nodes` — aggregate sample budgets (16 MiB and
      100,000). ASTs are charged by serialized size.
    * `:max_depth` and `:max_attributes` — per-tree XML limits (128 and 256).
    * `:max_fields` — element and attribute declarations in the XSD (10,000).
    * `:max_output_bytes` — maximum serialized XSD bytes (16 MiB).
    * `:max_operations` — validation budget for each sample (2,000,000).

  The generated document is subject to the XSD compiler's other default limits.
  Errors from a particular sample include its zero-based index in `details.sample`.
  """

  alias Formata.{Codec, Error, Schema, XML}
  alias Formata.Schema.{XMLInference.Builder, XMLSchema}
  alias Formata.XML.{Document, Element, Encoder, Limits, Parser}

  @type input :: XMLSchema.input() | [XMLSchema.input(), ...]
  @type errors :: [Error.t(), ...]
  @fields [backend: __MODULE__, format: :xml]
  @defaults %{
    types: :infer,
    max_samples: 256,
    max_fields: 10_000,
    max_output_bytes: 16 * 1024 * 1024,
    max_operations: 2_000_000
  }

  @doc "Returns an inferred XSD as an editable XML document."
  @spec infer(input, keyword) :: {:ok, Document.t()} | {:error, errors}
  def infer(source, opts \\ []) do
    with {:ok, schema} <- compile(source, opts), do: {:ok, schema.source}
  end

  @doc "Returns an inferred XSD serialized as UTF-8 XML."
  @spec generate(input, keyword) :: {:ok, binary} | {:error, errors}
  def generate(source, opts \\ []) do
    with {:ok, doc} <- infer(source, opts) do
      XML.encode(doc, max_bytes: Keyword.get(opts, :max_output_bytes, @defaults.max_output_bytes))
    end
  end

  @doc "Returns a compiled XML Schema for use with `Formata.validate/3`."
  @spec compile(input, keyword) :: {:ok, Schema.t()} | {:error, errors}
  def compile(source, opts \\ []) do
    with {:ok, config, limits} <- options(opts),
         {:ok, samples} <- samples(source, config.max_samples),
         {:ok, roots} <- read(samples, limits, [], 0),
         {:ok, doc} <- Builder.build(roots, config),
         {:ok, schema} <- compile_document(doc, config.max_output_bytes),
         :ok <- verify(roots, schema, config.max_operations) do
      {:ok, schema}
    end
  end

  defp options(opts) do
    if Keyword.keyword?(opts) and length(opts) == map_size(Map.new(opts)) do
      {specific, common} = Keyword.split(opts, Map.keys(@defaults))

      specs = [
        {:types, &(&1 in [:infer, :string]), ":infer or :string"},
        {:max_samples, &positive?/1, "a positive integer"},
        {:max_fields, &positive?/1, "a positive integer"},
        {:max_output_bytes, &positive?/1, "a positive integer"},
        {:max_operations, &positive?/1, "a positive integer"}
      ]

      with :ok <- Codec.check_options(specific, specs, @fields),
           {:ok, limits} <- Limits.parse(common) do
        {:ok, Map.merge(@defaults, Map.new(specific)), limits}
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

  defp positive?(value), do: is_integer(value) and value > 0

  defp samples([], _limit),
    do: Error.error(:schema, :invalid_input, "expected at least one XML sample", @fields)

  defp samples([_ | _] = many, limit) do
    case count(many, limit) do
      :ok ->
        {:ok, many}

      :invalid ->
        Error.error(:schema, :invalid_input, "expected a proper list of samples", @fields)

      :exceeded ->
        Error.error(
          :schema,
          :limit_exceeded,
          "XML inference max_samples exceeded",
          [details: %{limit: :max_samples, max: limit}] ++ @fields
        )
    end
  end

  defp samples(source, _limit), do: {:ok, [source]}

  defp count([], _), do: :ok
  defp count([_ | _], 0), do: :exceeded
  defp count([_ | rest], remaining), do: count(rest, remaining - 1)
  defp count(_, _), do: :invalid

  defp read([], _, roots, _), do: {:ok, Enum.reverse(roots)}

  defp read([source | rest], limits, roots, index) do
    case read_one(source, limits) do
      {:ok, root, bytes, nodes} ->
        remaining = %{
          limits
          | max_bytes: limits.max_bytes - bytes,
            max_nodes: limits.max_nodes - nodes
        }

        read(rest, remaining, [root | roots], index + 1)

      error ->
        at_sample(error, index)
    end
  end

  defp read_one(source, limits) when is_binary(source) do
    with {:ok, doc} <- Parser.decode(source, limits) do
      {:ok, doc.root, byte_size(source), nodes(doc)}
    end
  end

  defp read_one(tree, limits) when is_struct(tree, Document) or is_struct(tree, Element) do
    with {:ok, io} <- Encoder.encode_to_iodata(tree, limits) do
      root = if is_struct(tree, Document), do: tree.root, else: tree
      {:ok, root, IO.iodata_length(io), nodes(tree)}
    end
  end

  defp read_one(_, _),
    do:
      Error.error(:schema, :invalid_input, "expected XML text, a document or an element", @fields)

  defp nodes(%Document{} = doc), do: nodes(doc.root) + length(doc.prolog) + length(doc.epilog)
  defp nodes(%Element{children: children}), do: Enum.reduce(children, 1, &(nodes(&1) + &2))
  defp nodes(_), do: 1

  defp compile_document(doc, max_bytes) do
    case Schema.xml_schema(doc, max_bytes: max_bytes) do
      {:error, [%Error{code: :limit_exceeded, details: %{limit: :max_bytes}} = error]} ->
        {:error,
         [
           %{
             error
             | message: "XML inference max_output_bytes exceeded",
               details: %{error.details | limit: :max_output_bytes}
           }
         ]}

      result ->
        result
    end
  end

  # The parser or encoder already checked the tree and charged its size.
  # Verify the roots directly to avoid parsing a second time or charging
  # binaries against the size of their potentially larger serialization.
  defp verify(roots, schema, max_operations) do
    limits = %{
      max_operations: max_operations,
      allow_xsi_type_root: false,
      unparsed_entities: MapSet.new()
    }

    roots
    |> Enum.with_index()
    |> Enum.reduce_while(:ok, fn {root, index}, :ok ->
      case XMLSchema.Validator.validate(root, schema.compiled, limits) do
        :ok -> {:cont, :ok}
        error -> {:halt, at_sample(error, index)}
      end
    end)
  end

  defp at_sample({:error, errors}, index) do
    {:error, Enum.map(errors, &%{&1 | details: Map.put(&1.details, :sample, index)})}
  end
end
