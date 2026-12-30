defmodule Formata.XML.XSLT do
  @moduledoc """
  Compile and run an XML-output subset of XSLT 1.0.

  The source and stylesheet can be UTF-8 binaries, XML documents or standalone
  elements. A compiled stylesheet can be reused across documents. Its XPath
  expressions bind prefixes at the point of use in the stylesheet.

      iex> sheet = \"""
      ...> <xsl:stylesheet xmlns:xsl="http://www.w3.org/1999/XSL/Transform" version="1.0">
      ...>   <xsl:output omit-xml-declaration="yes"/>
      ...>   <xsl:template match="/">
      ...>     <total><xsl:value-of select="sum(cart/item/@price)"/></total>
      ...>   </xsl:template>
      ...> </xsl:stylesheet>
      ...> \"""
      iex> {:ok, program} = Formata.XML.XSLT.compile(sheet)
      iex> Formata.XML.XSLT.transform(~s(<cart><item price="3"/><item price="4"/></cart>), program)
      {:ok, "<total>7</total>"}

  Templates support matching and named calls, modes, parameters, lexical
  variables, branching, iteration, literal and computed XML nodes, copying
  and attribute value templates. Only XML 1.0 results with one document
  element are accepted. The serializer emits a UTF-8 declaration unless
  `xsl:output` specifies `omit-xml-declaration="yes"`.

  External resources, extension functions, imports, includes, DTDs and
  disabling output escaping are unsupported. See the XSLT guide for scope.

  ## Options

  Both operations accept the XML limits of `Formata.XML`. Each input gets
  a separate allowance. Results use the same depth, node and attribute
  limits. Transformation also accepts the following options.

    * `:params` — map of global stylesheet parameters, keyed by unqualified
      names or `{uri, local}` pairs. Values can be strings, booleans or numbers.
    * `:max_output_bytes` — serialized XML bytes (16 MiB).
    * `:max_operations` — shared instruction and XPath budget (2,000,000).
    * `:max_template_depth` — nested template invocations (256).
    * `:max_index_nodes` — source XPath nodes including attributes and
      namespaces (250,000).
    * `:max_string_bytes` — XPath and constructed strings (16 MiB).
  """
  alias Formata.Error
  alias Formata.XML.{Document, Element, Encoder, Limits, Parser, Syntax}
  alias Formata.XML.XSLT.{Compiler, Runtime}
  @enforce_keys [:program]
  defstruct [:program]
  @opaque t :: %__MODULE__{program: map}
  @type input :: binary | Document.t() | Element.t()
  @defaults %{
    max_output_bytes: 16_777_216,
    max_operations: 2_000_000,
    max_template_depth: 256,
    max_index_nodes: 250_000,
    max_string_bytes: 16_777_216
  }

  @doc "Checks the stylesheet and compiles its match patterns, expressions and instructions."
  @spec compile(input, keyword) :: {:ok, t} | {:error, Formata.XML.errors()}
  def compile(stylesheet, opts \\ []) do
    with :ok <- keywords(opts),
         {:ok, limits} <- Limits.parse(opts),
         do: program(stylesheet, limits)
  end

  defp program(sheet, limits) do
    with {:ok, doc} <- document(sheet, limits) do
      {:ok, %__MODULE__{program: Compiler.compile(doc.root)}}
    end
  catch
    {:xslt, error} -> {:error, [error]}
  end

  @doc "Transforms the source into one UTF-8 XML document."
  @spec transform(input, input | t, keyword) :: {:ok, binary} | {:error, Formata.XML.errors()}
  def transform(source, stylesheet, opts \\ []), do: execute(source, stylesheet, opts, :binary)

  @doc "Returns the validated result tree, including any declaration, comments and processing instructions."
  @spec transform_to_document(input, input | t, keyword) ::
          {:ok, Document.t()} | {:error, Formata.XML.errors()}
  def transform_to_document(source, stylesheet, opts \\ []),
    do: execute(source, stylesheet, opts, :document)

  defp execute(source, stylesheet, opts, mode) do
    with :ok <- keywords(opts),
         {args, xml} <- Keyword.split(opts, [:params | Map.keys(@defaults)]),
         {:ok, limits} <- Limits.parse(xml),
         {:ok, config} <- options(args),
         {:ok, sheet} <- compiled(stylesheet, limits),
         {:ok, doc} <- document(source, limits),
         result <- Runtime.transform(doc, sheet.program, config, limits),
         {:ok, data} <-
           Encoder.encode_to_iodata(result, %{limits | max_bytes: config.max_output_bytes}) do
      {:ok, if(mode == :document, do: result, else: IO.iodata_to_binary(data))}
    end
  catch
    {:xslt, error} ->
      {:error, [error]}

    {:xpath_error, code, message, details} ->
      Error.error(:transform, code, message, backend: __MODULE__, format: :xml, details: details)
  end

  defp compiled(%__MODULE__{} = sheet, _), do: {:ok, sheet}
  defp compiled(sheet, limits), do: program(sheet, limits)
  defp document(bytes, limits) when is_binary(bytes), do: Parser.decode(bytes, limits)
  defp document(%Element{} = el, limits), do: document(%Document{root: el}, limits)

  defp document(ast, limits) do
    with {:ok, _} <- Encoder.encode_to_iodata(ast, limits), do: {:ok, ast}
  end

  defp keywords(opts) do
    if Keyword.keyword?(opts) and length(opts) == map_size(Map.new(opts)),
      do: :ok,
      else: invalid()
  end

  defp options(opts) do
    {params, rest} = Keyword.pop(opts, :params, %{})
    config = Map.merge(@defaults, Map.new(rest))

    if is_map(params) and not is_struct(params) and
         Enum.all?(config, fn {_, n} -> is_integer(n) and n > 0 end) do
      {:ok, Map.put(config, :params, params(params, config))}
    else
      invalid()
    end
  end

  defp params(map, config) do
    Enum.reduce(map, %{}, fn {key, val}, acc ->
      key = if is_binary(key), do: {nil, key}, else: key

      unless valid_name?(key) and not Map.has_key?(acc, key) and valid_param?(val, config),
        do: fail(:invalid_option, "invalid or duplicate stylesheet parameter")

      Map.put(acc, key, if(is_integer(val), do: val * 1.0, else: val))
    end)
  end

  defp valid_name?({uri, local}),
    do:
      (is_nil(uri) or
         (is_binary(uri) and uri != "" and Syntax.valid_chars?(uri) and
            not String.contains?(uri, [" ", "\t", "\r", "\n"]))) and is_binary(local) and
        Syntax.valid_ncname?(local)

  defp valid_name?(_), do: false

  defp valid_param?(v, c) when is_binary(v),
    do: byte_size(v) <= c.max_string_bytes and Syntax.valid_chars?(v)

  defp valid_param?(v, _) when is_integer(v), do: abs(v) <= 9_007_199_254_740_991
  defp valid_param?(v, _), do: is_boolean(v) or is_float(v)

  defp invalid,
    do:
      Error.error(:unsupported, :invalid_option, "invalid XSLT options",
        backend: __MODULE__,
        format: :xml
      )

  @doc false
  def fail(code, message, details \\ %{}) do
    kind = if code == :unsupported_feature, do: :unsupported, else: :transform

    throw(
      {:xslt, Error.new(kind, code, message, backend: __MODULE__, format: :xml, details: details)}
    )
  end
end
