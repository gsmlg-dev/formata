defmodule Formata.XML.XSLT do
  @moduledoc """
  Compile and run a subset of XSLT 1.0 with XML, HTML and text output.

  The source and stylesheet can be binaries in any input encoding supported
  by `Formata.XML`, XML documents or standalone elements. Reuse a compiled
  stylesheet across documents. Its XPath expressions bind prefixes at the
  point of use in the stylesheet.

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
  and attribute value templates. Output defaults to UTF-8. The text method
  returns all descendant text. An unqualified HTML root selects HTML by
  default. For XML the serializer emits a declaration unless
  `xsl:output` specifies `omit-xml-declaration="yes"`.

  Imports and includes require an explicit compile-time `:resolver`. The
  callback receives a map with `:kind`, `:location`, `:uri` and `:base_uri`.
  Return `{:ok, source}` or `{:error, reason}`. Supply an optional `:base_uri`
  for the entry stylesheet. `:max_documents` defaults to 64, counting
  repeated references. Stylesheets share one `:max_bytes` limit. Compile-time
  options are invalid when transforming with a compiled stylesheet.
  Internal DTD processing is opt-in for each call via `dtd: :internal`.
  See `Formata.XML.DTD` for limits. External entities and extension
  execution remain disabled.

  The compile-time option `compatibility: :xalan` selects Xalan-style HTML
  serialization, limited language-aware collation and recovery of certain
  result construction errors. The default is `:strict`. Both modes keep
  escaping enabled unless `allow_disable_output_escaping: true` is supplied
  separately when compiling a trusted stylesheet. Raw markup from an
  `xsl:text` or `xsl:value-of` instruction can produce invalid or unsafe
  output. The document API always treats these values as ordinary text.

  Use `document()` to query more XML trees. The original stylesheet modules
  and the principal input are already available. Other URIs require an
  explicit runtime `:document_resolver`. Formata never opens files or
  network connections. It caches each document for one transformation.
  `key()` and `id()` use the document of the current context node.
  See the [XSLT guide](xslt.md) for URI references and lookup examples.

  ## Options

  Both operations accept the XML limits of `Formata.XML`. Each input gets
  a separate allowance. Results use the same depth, node and attribute
  limits. Transformation also accepts the following options.

    * `:params` — map of global stylesheet parameters, keyed by unqualified
      names or `{uri, local}` pairs. Values can be strings, booleans or numbers.
    * `:source_uri` — identifier and base URI of the principal input.
    * `:document_resolver` — one-argument function receiving a map with
      `:kind` set to `:document`, `:location`, `:base_uri` and `:uri`.
      Return `{:ok, xml}` or `{:error, reason}`. The compile-time resolver
      never handles runtime document requests.
    * `:max_external_documents` — distinct runtime documents fetched (64).
    * `:max_external_bytes` — cumulative bytes fetched at runtime (16 MiB).
    * `:on_message` — optional one-argument function called with
      `%{message: text, terminate: boolean}` for each `xsl:message`. By default
      no message is logged. Termination returns a `:terminated` error.
    * `:max_output_bytes` — serialized result bytes (16 MiB).
    * `:max_operations` — shared instruction and XPath budget (2,000,000).
    * `:max_template_depth` — nested template invocations (256).
    * `:max_index_nodes` — XPath nodes across all indexed trees including
      attributes and namespace nodes when needed (250,000).
    * `:max_key_entries` — distinct key name, value and source node
      associations across all key indexes (250,000).
    * `:max_key_bytes` — combined value bytes of distinct name/value pairs
      across all key indexes (16 MiB).
    * `:max_string_bytes` — XPath and constructed strings (16 MiB).
  """
  alias Formata.Error
  alias Formata.XML.{Document, Element, Encoder, Limits, Parser, Resource, Syntax}
  alias Formata.XML.XSLT.{Compiler, Encoding, Output, Result, Runtime, XMLOutput}
  @enforce_keys [:program]
  defstruct [:program]
  @opaque t :: %__MODULE__{program: map}
  @type input :: binary | Document.t() | Element.t()
  @module_options [
    :base_uri,
    :resolver,
    :max_documents,
    :compatibility,
    :allow_disable_output_escaping
  ]
  @runtime_options [:params, :on_message, :document_resolver, :source_uri]
  @defaults %{
    max_external_documents: 64,
    max_external_bytes: 16_777_216,
    max_output_bytes: 16_777_216,
    max_operations: 2_000_000,
    max_template_depth: 256,
    max_index_nodes: 250_000,
    max_key_entries: 250_000,
    max_key_bytes: 16_777_216,
    max_string_bytes: 16_777_216
  }

  @doc "Checks the stylesheet and compiles its match patterns, expressions and instructions."
  @spec compile(input, keyword) :: {:ok, t} | {:error, Formata.XML.errors()}
  def compile(stylesheet, opts \\ []) do
    with :ok <- keywords(opts),
         {modules, xml} <- Keyword.split(opts, @module_options),
         {:ok, limits} <- Limits.parse(xml),
         do: program(stylesheet, limits, modules)
  end

  defp program(sheet, limits, modules) do
    defaults = %{
      resolver: nil,
      base_uri: nil,
      max_documents: 64,
      compatibility: :strict,
      allow_disable_output_escaping: false
    }

    opts = Map.merge(defaults, Map.new(modules))

    with true <-
           opts.compatibility in [:strict, :xalan] and
             is_boolean(opts.allow_disable_output_escaping) and
             (is_nil(opts.resolver) or is_function(opts.resolver, 1)) and
             (is_nil(opts.base_uri) or (is_binary(opts.base_uri) and String.valid?(opts.base_uri))) and
             is_integer(opts.max_documents) and opts.max_documents > 0 do
      read = fn source, remaining -> read_document(source, %{limits | max_bytes: remaining}) end
      {doc, size} = read.(sheet, limits.max_bytes)
      program = Compiler.compile(doc, Map.put(opts, :bytes, limits.max_bytes - size), read)
      {:ok, %__MODULE__{program: program}}
    else
      _ -> invalid()
    end
  catch
    {tag, error} when tag in [:xslt, :xml_resource] -> {:error, [error]}
  end

  @doc "Serializes XML, HTML or text using the stylesheet encoding (UTF-8 by default)."
  @spec transform(input, input | t, keyword) :: {:ok, binary} | {:error, Formata.XML.errors()}
  def transform(source, stylesheet, opts \\ []), do: execute(source, stylesheet, opts, :binary)

  @doc "Returns the validated result tree, including any declaration, comments and processing instructions."
  @spec transform_to_document(input, input | t, keyword) ::
          {:ok, Document.t()} | {:error, Formata.XML.errors()}
  def transform_to_document(source, stylesheet, opts \\ []),
    do: execute(source, stylesheet, opts, :document)

  defp execute(source, stylesheet, opts, mode) do
    with :ok <- keywords(opts),
         {modules, rest} <- Keyword.split(opts, @module_options),
         {args, xml} <- Keyword.split(rest, @runtime_options ++ Map.keys(@defaults)),
         {:ok, limits} <- Limits.parse(xml),
         {:ok, config} <- options(args),
         {:ok, sheet} <- compiled(stylesheet, limits, modules) do
      {doc, _size} = read_document(source, limits)
      output = sheet.program.output

      config =
        Map.merge(config, %{
          compatibility: sheet.program.compatibility,
          allow_raw: mode == :binary and sheet.program.allow_disable_output_escaping
        })

      # Keep intermediate UTF-8 construction bounded even if the requested
      # wire encoding can use fewer bytes. Check the final wire size as well.
      max = config.max_output_bytes
      limit = if mode == :binary, do: Encoding.utf8_limit(output, max), else: max

      build =
        if output["method"] == "text" and mode == :binary,
          do: max(limits.max_bytes, limit),
          else: limit

      items = Runtime.transform(doc, sheet.program, %{config | max_output_bytes: build}, limits)

      cond do
        mode == :document ->
          doc = Result.document(items, output)
          XMLOutput.serialize(doc, output, %{limits | max_bytes: max}, mode, config)

        Output.method(items, output) == "xml" ->
          doc = XMLOutput.result(items, output, config.compatibility)

          with {:ok, data} <-
                 XMLOutput.serialize(doc, output, %{limits | max_bytes: limit}, mode, config),
               do: Encoding.encode(data, output, max)

        true ->
          with {:ok, data} <- Output.serialize(items, output, %{config | max_output_bytes: limit}),
               do: Encoding.encode(data, output, max)
      end
    end
  catch
    {tag, error} when tag in [:xslt, :xml_resource] ->
      {:error, [error]}

    {:xpath_error, code, message, details} ->
      Error.error(:transform, code, message, backend: __MODULE__, format: :xml, details: details)
  end

  defp compiled(%__MODULE__{} = sheet, _, []), do: {:ok, sheet}
  defp compiled(%__MODULE__{}, _, _), do: invalid()
  defp compiled(sheet, limits, modules), do: program(sheet, limits, modules)

  # Validate ASTs with the same limits as binary inputs and account for
  # their serialized byte size without flattening the encoder's iodata.
  @doc false
  def read_document(bytes, limits) when is_binary(bytes) do
    case Parser.decode(bytes, limits) do
      {:ok, doc} -> {doc, byte_size(bytes)}
      {:error, [error | _]} -> throw({:xslt, error})
    end
  end

  def read_document(%Element{} = el, limits), do: read_document(%Document{root: el}, limits)

  def read_document(ast, limits) do
    case Encoder.encode_to_iodata(ast, limits) do
      {:ok, data} -> {ast, IO.iodata_length(data)}
      {:error, [error | _]} -> throw({:xslt, error})
    end
  end

  defp keywords(opts) do
    if Keyword.keyword?(opts) and length(opts) == map_size(Map.new(opts)),
      do: :ok,
      else: invalid()
  end

  defp options(opts) do
    {params, rest} = Keyword.pop(opts, :params, %{})
    {handler, rest} = Keyword.pop(rest, :on_message)
    {resolver, rest} = Keyword.pop(rest, :document_resolver)
    {uri, rest} = Keyword.pop(rest, :source_uri)
    config = Map.merge(@defaults, Map.new(rest))

    if (is_nil(resolver) or is_function(resolver, 1)) and
         (is_nil(uri) or (is_binary(uri) and String.valid?(uri))) and
         (is_nil(handler) or is_function(handler, 1)) and is_map(params) and not is_struct(params) and
         Enum.all?(config, fn {_, n} -> is_integer(n) and n > 0 end) do
      config =
        Map.merge(config, %{
          params: params(params, config),
          on_message: handler,
          source_uri: if(uri, do: Resource.resolve(nil, uri)),
          document_resolver: resolver
        })

      {:ok, config}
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
