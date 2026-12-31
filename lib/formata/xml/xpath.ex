defmodule Formata.XML.XPath do
  @moduledoc """
  Native XPath 1.0 queries on a Formata XML document or element.

  Compile once to reuse the same expression and namespace bindings across
  documents. Compiled queries contain no document state. To reuse the same
  document index across expressions, call `prepare/2` once.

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
  arithmetic, boolean operators, all 13 axes and all 27 XPath 1.0 core
  functions. The evaluator never executes extension functions or resolves
  external resources.

  The `namespace` axis returns `Formata.XML.XPath.Namespace` structs, ordered
  by prefix with the default binding first. Each element owns distinct nodes
  for its in-scope bindings, including the implicit `xml` binding. Their string
  values are URIs, and their names are prefixes without a namespace URI.

  ## Variables and identifiers

  Pass a `:variables` map at evaluation time. Use a local name or a
  `{namespace_uri, local_name}` pair as the key. Bind a string, number,
  boolean, non-finite number atom, or a compiled query. Each compiled
  binding runs once in the original context without other variables.
  Use this to bind node-sets while preserving node identity.

      iex> alias Formata.XML
      iex> {:ok, doc} = XML.decode("<r><i xml:id='a'>one</i><i xml:id='b'>two</i></r>")
      iex> {:ok, items} = XML.XPath.compile("/r/i")
      iex> XML.xpath(doc, "$items[$pos]/text()", variables: %{"items" => items, "pos" => 2})
      {:ok, ["two"]}
      iex> XML.xpath(doc, "id($key)/text()", variables: %{"key" => "a"})
      {:ok, ["one"]}

  `id()` recognizes `xml:id` and attributes declared as `ID` in a document
  decoded with `dtd: :internal`. DTD declarations match the original prefix
  and local name of both the element and the attribute. A detached element
  has no document type. Pass `id_attributes: ["id", {"urn:app", "key"}]` for
  additional ID attributes by expanded name. Invalid identifiers are ignored.
  For duplicate values the first element in document order wins.

  ## Options

  Compilation accepts `:namespaces` (a map of string prefixes to namespace
  URIs), `:max_bytes` (16,384 expression bytes), and `:max_depth` (64 levels
  of nested functions, predicates, parentheses and unary negatives).

  Evaluation accepts `:max_nodes` (250,000 indexed nodes including document
  and attributes plus namespace nodes when requested),
  `:max_operations` (2,000,000 units for expression evaluation,
  axis visits, comparisons and string processing), and `:max_string_bytes`
  (16 MiB per XPath string). All limits are per call. The input XML codec
  has its own separate resource limits.
  """

  alias Formata.{Codec, Error}
  alias Formata.XML.{Attribute, Document, Element, Namespaces, Syntax}
  alias Formata.XML.XPath.{Context, Evaluator, Lexer, Numbers, Parser}

  @enforce_keys [:expression]
  defstruct [:expression]
  @opaque t :: %__MODULE__{expression: term()}
  @type source :: Document.t() | Element.t() | Context.t()
  @type result ::
          [Document.t() | Element.child() | Attribute.t() | Formata.XML.XPath.Namespace.t()]
          | String.t()
          | boolean()
          | float()
          | :nan
          | :infinity
          | :negative_infinity

  @defaults %{max_operations: 2_000_000, max_nodes: 250_000, max_string_bytes: 16_777_216}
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
        # Compiled expanded names should not keep a large input buffer alive.
        bindings =
          for {prefix, uri} <- Keyword.get(opts, :namespaces, %{}),
              into: Namespaces.initial(),
              do: {prefix, Lexer.compact(uri)}

        with {:ok, ast} <- Parser.parse(expression, bindings, Keyword.get(opts, :max_depth, 64)),
             do: {:ok, %__MODULE__{expression: ast}}
      end
    end
  end

  @doc """
  Index a document or standalone element once for multiple queries.

      iex> alias Formata.XML
      iex> {:ok, doc} = XML.decode("<r><i n='1'/><i n='2'/></r>")
      iex> {:ok, ctx} = XML.XPath.prepare(doc)
      iex> XML.xpath(ctx, "sum(//i/@n)")
      {:ok, 3.0}
      iex> XML.xpath(ctx, "count(//i)")
      {:ok, 2.0}

  Preparation accepts `:id_attributes`, `:max_nodes`, `:max_operations`
  and `:max_string_bytes`. In-scope namespace nodes are included by default.
  Pass `namespace_nodes: false` to omit them. In that case queries using
  the namespace axis, including variable selectors, return an error.

  Each evaluation starts with a fresh operation budget. Per-query limits
  may tighten the preparation limits. Configure ID attributes only once,
  at preparation time. Prefix bindings for expressions still belong to
  compilation. Rebuild the context to query a different document.
  """
  @spec prepare(Document.t() | Element.t(), keyword()) ::
          {:ok, Context.t()} | {:error, Formata.XML.errors()}
  def prepare(source, opts \\ []) do
    specs = [{:namespace_nodes, &is_boolean/1, "a boolean"}, identifier_spec() | limit_specs()]

    with :ok <- check(opts, specs) do
      Evaluator.prepare(
        source,
        limits(opts),
        identifiers(opts),
        Keyword.get(opts, :namespace_nodes, true)
      )
    end
  end

  @doc """
  Evaluates a string or a compiled query. Compilation options apply only
  to string expressions. Use `Formata.XML.decode/2` to parse XML first.
  """
  @spec evaluate(source(), binary() | t(), keyword()) ::
          {:ok, result()} | {:error, Formata.XML.errors()}
  def evaluate(source, expression, opts \\ []), do: execute(source, expression, opts, :value)

  @doc false
  @spec element_path(source(), binary() | t(), keyword()) ::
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
    specs = [
      {:variables, &(is_map(&1) and not is_struct(&1)), "a map of XPath variable bindings"}
      | limit_specs()
    ]

    specs = if is_struct(source, Context), do: specs, else: [identifier_spec() | specs]

    with :ok <- check(opts, specs),
         {:ok, vars} <- bindings(Keyword.get(opts, :variables, %{})) do
      config =
        case source do
          %Context{limits: caps} ->
            Map.merge(caps, Map.take(Map.new(opts), Map.keys(@defaults)), fn _, cap, value ->
              min(cap, value)
            end)

          _ ->
            Map.put(limits(opts), :id_attributes, identifiers(opts))
        end

      Evaluator.evaluate(source, ast, Map.put(config, :variables, vars), result)
    end
  end

  defp execute(_, _, opts, _) when not is_list(opts), do: invalid_options()

  defp execute(_, _, _, _) do
    Error.error(:transform, :invalid_selection, "expected an XPath string or compiled query",
      backend: __MODULE__,
      format: :xml
    )
  end

  defp bindings(map) do
    Enum.reduce_while(map, {:ok, %{}}, fn {name, value}, {:ok, acc} ->
      with true <- valid_name?(name),
           key = expanded(name),
           false <- Map.has_key?(acc, key),
           {:ok, v} <- binding_value(value) do
        {:cont, {:ok, Map.put(acc, key, v)}}
      else
        _ ->
          {:halt,
           Error.error(
             :unsupported,
             :invalid_option,
             "invalid or duplicate XPath variable binding",
             backend: __MODULE__,
             format: :xml,
             details: %{option: :variables}
           )}
      end
    end)
  end

  defp binding_value(%__MODULE__{expression: expr}), do: {:ok, {:query, expr}}

  defp binding_value(v) when is_binary(v),
    do: if(Syntax.valid_chars?(v), do: {:ok, v}, else: :error)

  defp binding_value(v)
       when is_float(v) or v in [true, false, :nan, :infinity, :negative_infinity], do: {:ok, v}

  defp binding_value(v) when is_integer(v), do: {:ok, Numbers.from_integer(v)}
  defp binding_value(_), do: :error

  defp valid_name?({nil, local}), do: Syntax.valid_ncname?(local)

  defp valid_name?({uri, local}) when is_binary(uri) and uri != "",
    do: Syntax.valid_chars?(uri) and Syntax.valid_ncname?(local)

  defp valid_name?(local), do: Syntax.valid_ncname?(local)
  defp expanded(local) when is_binary(local), do: {nil, local}
  defp expanded(pair), do: pair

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

  defp identifier_spec,
    do: {:id_attributes, &valid_identifiers?/1, "a list of ID attribute names"}

  defp valid_identifiers?([]), do: true
  defp valid_identifiers?([name | tail]), do: valid_name?(name) and valid_identifiers?(tail)
  defp valid_identifiers?(_), do: false
  defp identifiers(opts), do: opts |> Keyword.get(:id_attributes, []) |> MapSet.new(&expanded/1)
  defp limit_specs, do: Enum.map(Map.keys(@defaults), &positive/1)
  defp limits(opts), do: Map.merge(@defaults, Map.take(Map.new(opts), Map.keys(@defaults)))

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
