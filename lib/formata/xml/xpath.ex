defmodule Formata.XML.XPath do
  @moduledoc """
  Native XPath 1.0 queries on a Formata XML document or element.

  Compile once to reuse the same expression and namespace bindings across
  documents. Compiled queries contain no document state.

      iex> alias Formata.XML
      iex> {:ok, doc} = XML.decode(~s(<r xmlns="urn:feed"><i>01</i><i>02</i></r>))
      iex> {:ok, query} = XML.XPath.compile("//f:i[2]/text()", namespaces: %{"f" => "urn:feed"})
      iex> XML.xpath(doc, query)
      {:ok, ["02"]}
      iex> XML.xpath(doc, "count(/*/*)")
      {:ok, 2.0}

  The initial context of a document is the document node. An element is the
  context of its own standalone tree, with a synthetic document as its parent.
  A leading slash always starts at the document node. Unprefixed tests select
  names without a namespace. Supply an explicit prefix even for a default
  namespace. The prefix "xml" is predefined.

  Node-sets return a list in document order, with each occurrence selected
  at most once. Elements and attributes remain structs. Text is a binary
  coalesced across adjacent text and CDATA. Empty node-sets return an empty
  list. Scalar expressions return booleans, strings or floating-point numbers.
  Non-finite numbers use the atoms `:nan`, `:infinity` and `:negative_infinity`.

  Supports location paths, general filters, predicates, union, comparisons,
  arithmetic, boolean operators, all axes except `namespace`, and the XPath
  1.0 core functions except `id()`. Variables and extension functions are
  unsupported. The evaluator never runs Elixir source or resolves external
  resources.

  ## Options

  Compilation accepts `:namespaces` (a map of string prefixes to namespace
  URIs), `:max_bytes` (16,384 expression bytes), and `:max_depth` (64 levels
  of nested functions, predicates, parentheses and unary negatives).

  Evaluation accepts `:max_nodes` (250,000 indexed nodes including document
  and attributes), `:max_operations` (2,000,000 units for expression evaluation,
  axis visits, comparisons and string processing), and `:max_string_bytes`
  (16 MiB per XPath string). All limits are per call. The input XML codec
  has its own separate resource limits.
  """

  alias Formata.{Codec, Error}
  alias Formata.XML.{Attribute, Document, Element, Namespaces, Syntax}
  alias Formata.XML.XPath.{Evaluator, Parser}

  @enforce_keys [:expression]
  defstruct [:expression]
  @opaque t :: %__MODULE__{expression: term()}
  @type result ::
          [Document.t() | Element.child() | Attribute.t()]
          | String.t()
          | boolean()
          | float()
          | :nan
          | :infinity
          | :negative_infinity

  @compile_keys [:namespaces, :max_bytes, :max_depth]

  @doc "Parses an expression and resolves its prefixes independently of the input tree."
  @spec compile(binary(), keyword()) :: {:ok, t()} | {:error, Formata.XML.errors()}
  def compile(expression, opts \\ []) when is_binary(expression) and is_list(opts) do
    specs = [
      {:namespaces, &valid_bindings?/1, "a map of non-empty XML prefix bindings"},
      {:max_depth, &(is_integer(&1) and &1 >= 0), "a non-negative integer"},
      positive(:max_bytes)
    ]

    with :ok <- check(opts, specs) do
      max = Keyword.get(opts, :max_bytes, 16_384)

      if byte_size(expression) > max do
        Error.error(:parse, :limit_exceeded, "XPath max_bytes exceeded",
          backend: __MODULE__,
          format: :xml,
          details: %{limit: :max_bytes, max: max, actual: byte_size(expression)}
        )
      else
        bindings = Map.merge(Namespaces.initial(), Keyword.get(opts, :namespaces, %{}))

        with {:ok, ast} <- Parser.parse(expression, bindings, Keyword.get(opts, :max_depth, 64)),
             do: {:ok, %__MODULE__{expression: ast}}
      end
    end
  end

  @doc """
  Evaluates a string or a compiled query. Compilation options apply only
  to string expressions. Use `Formata.XML.decode/2` to parse XML first.
  """
  @spec evaluate(Document.t() | Element.t(), binary() | t(), keyword()) ::
          {:ok, result()} | {:error, Formata.XML.errors()}
  def evaluate(source, expression, opts \\ []), do: execute(source, expression, opts, :value)

  @doc false
  @spec element_path(Document.t() | Element.t(), binary() | t(), keyword()) ::
          {:ok, [Element.t(), ...]} | {:error, Formata.XML.errors()}
  def element_path(source, expression, opts), do: execute(source, expression, opts, :element_path)

  defp execute(source, expression, opts, result) when is_binary(expression) and is_list(opts) do
    if Keyword.keyword?(opts) do
      {compiler, runtime} = Keyword.split(opts, @compile_keys)

      with {:ok, query} <- compile(expression, compiler),
           do: execute(source, query, runtime, result)
    else
      invalid_options()
    end
  end

  defp execute(source, %__MODULE__{expression: ast}, opts, result) when is_list(opts) do
    defaults = %{max_operations: 2_000_000, max_nodes: 250_000, max_string_bytes: 16_777_216}

    with :ok <- check(opts, Enum.map(Map.keys(defaults), &positive/1)) do
      Evaluator.evaluate(source, ast, Map.merge(defaults, Map.new(opts)), result)
    end
  end

  defp execute(_, _, opts, :element_path) when not is_list(opts), do: invalid_options()

  defp execute(_, _, _, :element_path) do
    Error.error(:transform, :invalid_selection, "expected an XPath string or compiled query",
      backend: __MODULE__,
      format: :xml
    )
  end

  defp check(opts, specs) do
    if Keyword.keyword?(opts) and length(opts) == map_size(Map.new(opts)),
      do: Codec.check_options(opts, specs, backend: __MODULE__, format: :xml),
      else: invalid_options()
  end

  defp invalid_options do
    Error.error(:unsupported, :invalid_option, "expected unique XPath keyword options",
      backend: __MODULE__,
      format: :xml
    )
  end

  defp positive(key), do: {key, &(is_integer(&1) and &1 > 0), "a positive integer"}

  defp valid_bindings?(map) when is_map(map) and not is_struct(map) do
    Enum.all?(map, fn
      {prefix, uri} when is_binary(prefix) and is_binary(uri) ->
        Syntax.valid_ncname?(prefix) and Syntax.valid_chars?(uri) and
          match?(
            {:ok, _, _, _, _},
            Namespaces.resolve("r", [{"xmlns:" <> prefix, uri}], Namespaces.initial())
          )

      _ ->
        false
    end)
  end

  defp valid_bindings?(_), do: false
end
