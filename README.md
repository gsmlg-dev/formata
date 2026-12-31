# Formata

Composable data codecs, schemas, and validation for Elixir.

Formata decodes and encodes **JSON** (with opt-in comments and trailing
commas, and an incremental parser for streamed output), **JSON5**, **TOML**,
**YAML**, and **XML**. It validates data against **native schemas**
(`Formata.NativeSchema`), **JSON Schema** (Draft 7 and Draft 2020-12), and
**XML Schema** (a subset of XSD 1.0). Query XML with XPath 1.0 and
transform it with a subset of XSLT 1.0. Formata also reads image metadata with
`Formata.ImageInfo`. It keeps every lossy step explicit.

It is a plain functional library: no processes, no global state, no caches.

## Installation

```elixir
def deps do
  [
    {:formata, "~> 0.25.0"}
  ]
end
```

Requires Elixir 1.18 or later (the forked schema backends use Elixir 1.18's
built-in `JSON` module) and Erlang/OTP 28 or later. CI covers the minimum
(Elixir 1.18 on OTP 28) and Elixir 1.20 on OTP 28.

Formata has **no runtime dependencies**. The XML tools are written in Elixir.
The maintained forks use the `Formata` namespace so they can coexist with
the original packages. They include `Formata.JSON.Backend` (from `jason`), `Formata.TOML`
(`gsmlg_toml`), `Formata.YAML.Reader` and `formata_yaml` (`yaml_elixir`,
`yamerl`), `Formata.YAML.Writer` (`ymlr`), `Formata.NativeSchema`
(`backplane_schema`), `Formata.JSONSchema` (`backplane_json_schema`),
`Formata.JSONPointer` (`ex_json_pointer`), and `Formata.ImageInfo`
(`ex_image_info`). The public fork modules are `Formata.NativeSchema` for
native schema definitions and `Formata.ImageInfo` for image inspection.
Versions, licenses, and modifications are listed in [NOTICE.md](NOTICE.md).

### Namespace migration

Native schema definitions now import `Formata.NativeSchema` instead of
`Formata.Backplane.Schema`; its public error and walker modules are
`Formata.NativeSchema.Error` and `Formata.NativeSchema.Walker`. The other
backend modules also use Formata's own names, as listed above. Old backend
module names have been removed without compatibility aliases. Recompile
stored schema definitions after updating; compiled schema structs and error
metadata now reference the new modules.

Tests and helpers follow the same namespaces under `test/formata/` and
`test/support/formata/`. Fixtures are grouped by backend under `test/fixtures/`;
their `PROVENANCE.md` files retain the upstream sources and licenses.

## The workflow

Create a schema, decode a document, validate it, inspect errors, and encode or
convert the data:

```elixir
iex> {:ok, schema} =
...>   Formata.Schema.native(%{
...>     name: {:required, {:string, min: 1}},
...>     port: {:required, {:integer, range: {1, 65_535}}},
...>     tags: {:list, :string}
...>   })
iex> {:ok, config} = Formata.decode(~s({"name": "api", "port": 8080, "tags": ["web"]}), :json)
iex> Formata.validate(config, schema)
:ok
iex> Formata.encode(config, :toml)
{:ok, "name = \"api\"\nport = 8080\ntags = [\"web\"]\n"}
iex> {:error, [error]} = Formata.validate(%{config | "port" => 0}, schema)
iex> {error.kind, error.code, error.path}
{:validation, :range, ["port"]}
```

The same with a JSON Schema document:

```elixir
iex> {:ok, schema} =
...>   Formata.Schema.json_schema(%{
...>     "type" => "object",
...>     "required" => ["port"],
...>     "properties" => %{"port" => %{"type" => "integer", "minimum" => 1}},
...>     "additionalProperties" => false
...>   })
iex> schema.dialect
:draft2020_12
iex> {:ok, config} = Formata.decode("port: 8080\n", :yaml)
iex> Formata.validate(config, schema)
:ok
iex> {:error, [%Formata.Error{kind: :validation, path: ["extra"]}]} =
...>   Formata.validate(Map.put(config, "extra", true), schema)
```

Converting between formats, with an explicit transformation for a value the
target cannot represent:

```elixir
iex> Formata.convert(~s({"name": "api", "debug": null}), :json, :yaml)
{:ok, "---\ndebug:\nname: api\n"}
iex> {:error, [%Formata.Error{kind: :encode, code: :unrepresentable, path: ["debug"]}]} =
...>   Formata.convert(~s({"name": "api", "debug": null}), :json, :toml)
iex> Formata.convert(~s({"name": "api", "debug": null}), :json, :toml, transforms: [:drop_nils])
{:ok, "name = \"api\"\n"}
```

## Public API

| Function | Result |
| --- | --- |
| `Formata.decode(input, format, opts \\ [])` | `{:ok, data}` |
| `Formata.encode(data, format, opts \\ [])` | `{:ok, binary}` |
| `Formata.convert(input, from, to, opts \\ [])` | `{:ok, binary}` |
| `Formata.Schema.compile(kind, definition, opts \\ [])` | `{:ok, %Formata.Schema{}}` |
| `Formata.Schema.check(kind, definition, opts \\ [])` | `:ok` |
| `Formata.validate(data, schema, opts \\ [])` | `:ok` |
| `Formata.cast(data, schema, opts \\ [])` | `{:ok, data}` |
| `Formata.Transform.*` | `{:ok, data}` |

`format` is `:json`, `:json5`, `:toml`, `:yaml`, `:xml`, or a module implementing
`Formata.Codec`. The schema kinds are `:native`, `:json_schema`, and
`:xml_schema`. Each has a shortcut on `Formata.Schema` with the same name.

The operations above report expected failures as `{:error, errors}` with a
non-empty list of `%Formata.Error{}`.

## Image metadata

`Formata.ImageInfo.info/1` detects the format from an image binary and returns
`{mime_type, width, height, variant}` or `nil` when it cannot read the
dimensions. Use `type/1` for the MIME type and variant, or `seems?/1` for
the apparent format as an atom. All three functions accept an optional format
as the second argument.

```elixir
image = File.read!("photo.jpg")
Formata.ImageInfo.info(image)
# {"image/jpeg", 1920, 1080, "baseJPEG"}
```

## Schemas

Each schema kind has its own compiler and validator. A compiled
`%Formata.Schema{}` records its `kind`, `dialect` (`nil` for native schemas),
`backend`, and the backend's `compiled` representation. Compile once and
reuse it. Conversion between schema languages is always explicit.

### Native schemas

Native definitions are `Formata.NativeSchema` data: maps of field names to types
such as `:string`, `{:integer, gte: 0}`, `{:required, t}`, `{:list, t}`,
`{:enum, values}`, `{:either, {a, b}}`, `{:custom, fun}`, and nested maps. Atom
schema keys match string data keys. Reusable and recursive definitions use
`Formata.NativeSchema.defschema/3` with `{:ref, {Module, name}}`; definitions are
data, so they can also be composed with `Formata.Schema.Native.merge/2`,
`select/2`, and `except/2`.

```elixir
iex> defmodule MyApp.Schemas do
...>   import Formata.NativeSchema
...>   defschema :node, %{name: {:required, :string}, children: {:list, {:ref, :node}}}
...> end
iex> {:ok, tree} = Formata.Schema.native({:ref, {MyApp.Schemas, :node}})
iex> Formata.validate(%{"name" => "root", "children" => [%{"name" => "leaf"}]}, tree)
:ok
iex> {:error, [%Formata.Error{code: :required, path: ["children", 0, "name"]}]} =
...>   Formata.validate(%{"name" => "root", "children" => [%{}]}, tree)
```

### Native schema interchange

`Formata.Schema.Native.to_json_schema(definition, exclude_meta_keys: [:default])`
returns `{:ok, document}` for MCP/discovery wire descriptions. Unsupported
custom/dynamic validators return structured errors by default; explicitly use
`on_unsupported: :omit` to publish an unconstrained description for those nodes.
Native first-match unions export as `anyOf`. Native validation remains authoritative.

`Formata.Schema.Native.from_json_schema(document)` imports a conservative
Draft 7 subset into native definitions, with string keys and no atom creation.
Primitives, numeric/string constraints, objects, lists, enums, constants and
`anyOf` are supported. `oneOf`, references, formats, closed objects, unknown
keywords and unsupported assertion combinations return `:conversion_unsupported`
errors instead of being dropped. Imported definitions use native absent/nil
and unknown-field semantics. Use `Formata.Schema.json_schema/2` to validate
JSON Schema semantics directly, including exclusive `oneOf`.

### JSON Schema

Documents are JSON-compatible maps or `true`/`false`. The dialect comes from a
recognized `$schema`, from `dialect: :draft7 | :draft2020_12`, or defaults to
Draft 2020-12; conflicts are errors. `format` is an annotation unless
`format_assertion: true`. Local references resolve without I/O; remote
references require an explicit `:loader` function. Formata never accesses the
network. See `Formata.Schema.JSONSchema`.

JSON Schema compilation now checks standard keyword shapes against the
built-in meta-schema. Malformed constraints return schema errors before
instance validation. For registration, use the explicit eager preflight:

```elixir
Formata.Schema.JSONSchema.check_document(%{"type" => "object", "required" => true})
# {:error, [%Formata.Error{kind: :schema, schema_path: ["required"], ...}]}

Formata.Schema.JSONSchema.preflight(%{
  "anyOf" => [true, %{"$ref" => "#/$defs/missing"}]
})
# {:error, [%Formata.Error{code: :unresolved_ref, ...}]}
```

`preflight/2` returns `{:ok, compiled_schema}` after auditing references in
unused branches and definitions. Scoped IDs, anchors, recursive pointers and
static dynamic-reference targets are checked without expanding recursive
schemas. Annotation/instance values such as `default` and `const` are not
schema locations unless selected by a reference. External references require
an explicit `registry: %{uri => schema}` or `loader:`; loaded resources are
validated and captured so later validation performs no external I/O.

Registration limits default to depth 128, 100,000 total nodes, 1 MiB per
resource (Erlang term size), 10,000 references and 1,000 resources. Configure
`max_depth`, `max_nodes`, `max_bytes`, `max_refs` and `max_resources` explicitly;
exhaustion returns `:limit_exceeded`, and invalid options return
`:invalid_option`. `check_document/2` checks document shape and structural
limits; ordinary `Schema.check/3` does not perform an eager reference audit.

### XML Schema

Compile an XSD 1.0 schema and validate XML directly. Both the
schema and the instance can be XML binaries, `%Formata.XML.Document{}`
values, or standalone `%Formata.XML.Element{}` values.

```elixir
iex> xsd = """
...> <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">
...>   <xs:element name="quantity" type="xs:positiveInteger"/>
...> </xs:schema>
...> """
iex> {:ok, schema} = Formata.Schema.xml_schema(xsd)
iex> schema.dialect
:xsd_1_0
iex> {:ok, doc} = Formata.decode("<quantity>007</quantity>", :xml)
iex> Formata.validate(doc, schema)
:ok
iex> {:error, [error]} = Formata.validate("<quantity>0</quantity>", schema)
iex> {error.kind, error.path}
{:validation, []}
```

`Formata.Schema.xml_schema(xsd, opts)` calls
`Formata.Schema.compile(:xml_schema, xsd, opts)`. To check the schema alone,
use `Formata.Schema.check(:xml_schema, xsd, opts)`.

`Formata.Schema.XMLSchema` supports substitution groups, named groups,
type extension and restriction, derived `xsi:type`, wildcards, keys,
uniqueness, key references and document-wide ID references. QName and
NOTATION values compare by namespace URI and local name. Patterns support
Unicode blocks such as `\p{IsGreek}`. Validation reports the first error
and preserves the input tree. An empty path refers to the root element.

For `xs:include`, `xs:import` or `xs:redefine`, supply a compile-time `resolver`.
It receives a map with `kind`, `namespace`, `base_uri`, `location` and `uri`
and returns `{:ok, source}`, `:unavailable` or `{:error, reason}`. See
`Formata.Schema.XMLSchema` for a catalog example. Formata never opens files
or URLs automatically. It ignores schema location hints in instances.

The [XML input limits](#xml-documents-and-streaming) apply to both inputs.
Compilation shares the byte budget across schemas and defaults to
`max_documents: 64`, `max_components: 100_000` and `max_derivation_depth: 64`.
Validation defaults to `max_operations: 2_000_000`. For `xs:ENTITY` and
`xs:ENTITIES`, pass a trusted set of declared names as `:unparsed_entities`
at validation time. Internal DTDs cannot supply unparsed entities.

The default `lexical_mode: :standard` uses current runtime character categories.
Compile with `lexical_mode: :legacy` for historical Unicode 3.2 categories,
older regular expression syntax and the original `--MM--` form of `xs:gMonth`.
For a locationless import of the XML namespace, your resolver can supply
`Formata.Schema.XMLSchema.xml_namespace_schema/0`. XSD 1.1 assertions
remain unsupported. The [W3C regression profiles](docs/xsd-conformance.md)
cover both the June 2007 suite and revised XSD 1.0 verdicts.

### Infer XML Schema from samples

Pass XML trees or binaries with the same root name to `Formata.Schema.infer_xml_schema/2`
for an editable XSD document. `Formata.Schema.XMLInference.generate/2` returns
XSD bytes and `Formata.Schema.XMLInference.compile/2` returns a validator.

```elixir
iex> {:ok, doc} = Formata.XML.decode("<r><qty>3</qty></r>")
iex> {:ok, xsd} = Formata.Schema.infer_xml_schema([doc, "<r><qty>7</qty><note>ok</note></r>"])
iex> {:ok, schema} = Formata.Schema.xml_schema(xsd)
iex> Formata.validate("<r><qty>4</qty></r>", schema)
:ok
```

The inferred schema is checked against every input. Review it before enforcing
a contract, especially for optional fields and interleaved children. See
[XML Schema inference](docs/xml-inference.md) for namespace and type rules.

## Pure validation versus casting

`Formata.validate/3` checks data exactly as given and returns `:ok` or errors.
It never coerces, inserts defaults, or removes fields, and it never validates a
modified copy of the data.

```elixir
iex> {:ok, strict} = Formata.Schema.native(%{"n" => :integer})
iex> {:error, [%Formata.Error{code: :type}]} = Formata.validate(%{"n" => "42"}, strict)
iex> {:ok, coercing} = Formata.Schema.native(%{"n" => {:coerce, :integer}})
iex> Formata.cast(%{"n" => "42"}, coercing)
{:ok, %{"n" => 42}}
iex> {:error, [%Formata.Error{kind: :unsupported, code: :pure_validation_unsupported}]} =
...>   Formata.validate(%{"n" => "42"}, coercing)
```

For native schemas, pure validation supports a documented non-transforming
subset of `Formata.NativeSchema`. Defaults, coercions, transforms, encoders, and
run-time-computed schemas are rejected *before anything runs*, with the schema
path of the construct. Custom validators run in the native engine and must
return `:ok` or an error; one that returns a new value is reported as
`:non_pure_custom`.

`Formata.cast/3` runs the full native engine: defaults, coercion, constraint
checks, then transforms (see `Formata.Schema.Native` for the exact order).
`cast/3` returns an `:unsupported` error for JSON Schema and XML Schema.
Validation leaves XML text intact and inserts no defaults into JSON or XML.

### Unknown fields (native schemas)

| | `validate/3` | `cast/3` |
| --- | --- | --- |
| `unknown: :allow` | default | kept |
| `unknown: :reject` | `:unknown_field` errors | `:unknown_field` errors |
| `unknown: :strip` | not accepted | default |

JSON Schema documents control their own additional properties; there is no
facade option to override `additionalProperties` or `unevaluatedProperties`.

## JSON, JSONC-style options, JSON5, and streaming

`:json` is strict RFC 8259 by default. Two independent decode options accept
the common extensions of configuration files ("JSONC"); there is no separate
JSONC codec:

```elixir
iex> Formata.decode(~s({"a": [1, 2,],}), :json)
...> |> then(fn {:error, [error]} -> error.code end)
:syntax
iex> Formata.decode(~s({"a": [1, 2,],}), :json, trailing_commas: true)
{:ok, %{"a" => [1, 2]}}
iex> Formata.decode("// settings\n{\"url\": \"https://x.dev//a\" /* note */}", :json, comments: true)
{:ok, %{"url" => "https://x.dev//a"}}
```

`comments: true` accepts `//` and `/* */` comments where whitespace is
allowed; `trailing_commas: true` accepts one comma after the last element.
Neither implies the other, and empty slots (`[1,,2]`, `{,}`) are always
errors. Encoding to `:json` always produces strict JSON. Unknown or invalid
options are `:invalid_option` errors. For a `.jsonc` file, pass
`comments: true, trailing_commas: true` (or only what the file format allows).

`:json5` is a separate codec for [JSON5 1.0.0](https://spec.json5.org/):

```elixir
iex> Formata.decode("{name: 'Ada', id: 0x2A, ratio: .5, max: Infinity,}", :json5)
{:ok, %{"name" => "Ada", "id" => 42, "ratio" => 0.5, "max" => :infinity}}
iex> Formata.encode(%{"max" => :infinity}, :json5)
{:ok, ~s({"max":Infinity})}
iex> {:error, [%Formata.Error{kind: :encode, code: :unrepresentable, path: ["max"]}]} =
...>   Formata.convert("{max: Infinity}", :json5, :json)
```

`Formata.Codec.JSON.Stream` parses **one** JSON document that arrives in
chunks cut at arbitrary bytes, for example an LLM's streamed tool arguments.
It emits structure, key, and complete scalar events as soon as they are
known, and it never re-parses earlier input:

```elixir
iex> alias Formata.Codec.JSON.Stream, as: JSONStream
iex> {:ok, parser} = JSONStream.new()
iex> {:ok, events, parser} = JSONStream.feed(parser, ~s({"city": "Par))
iex> events
[{:start_object, []}, {:key, ["city"], "city"}]
iex> {:ok, events, parser} = JSONStream.feed(parser, ~s(is", "days": 3))
iex> events
[{:value, ["city"], "Paris"}, {:key, ["days"], "days"}]
iex> {:error, [%Formata.Error{code: :incomplete}]} = JSONStream.finish(parser)
iex> {:ok, events, parser} = JSONStream.feed(parser, "}")
iex> events
[{:value, ["days"], 3}, {:end_object, []}]
iex> JSONStream.finish(parser)
{:ok, []}
```

Events are provisional: only a successful `finish/1` means the document is
complete and valid. Do not run side effects (such as a tool call) from
partial events; wait for `finish/1`, then validate the data. `decode_stream/2`
wraps the parser as a lazy stream of `{:ok, event}` items that ends with
`{:error, errors}` on failure. See `Formata.Codec.JSON.Stream` for options
(`string_deltas`, resource limits) and the memory model.

JSON Lines (NDJSON) are a sequence of independent documents, not one document
in chunks. Formata has no JSON Lines codec; decode each line:

```elixir
File.stream!("events.jsonl")
|> Stream.map(&String.trim_trailing(&1, "\n"))
|> Stream.map(&String.trim_trailing(&1, "\r"))
|> Stream.reject(&(&1 == ""))
|> Stream.map(&Formata.decode(&1, :json))
```

Whether blank lines are allowed and how line numbers are reported is up to
the caller (`Stream.with_index/2`).

## Phoenix and Plug

`Formata.JSON` can be Phoenix's JSON library:

```elixir
# config/config.exs
config :phoenix, :json_library, Formata.JSON
```

Decoding (request bodies through `Plug.Parsers` with
`json_decoder: Phoenix.json_library()`, socket messages) uses Formata's
strict decoder: string keys, and duplicate keys rejected with a
`Formata.Error`, which `Plug.Parsers` reports as HTTP 400. Encoding delegates
to Elixir's built-in `JSON`, so atom keys and values and structs that
`@derive JSON.Encoder` work as in a default Phoenix application. Decode
options go through Plug's MFA form:
`json_decoder: {Formata.JSON, :decode!, [[comments: true]]}`.

```elixir
iex> Formata.JSON.encode!(%{status: :ok, items: [1, nil]})
~s({"status":"ok","items":[1,null]})
iex> Formata.JSON.decode!(~s({"items": [1, null]}))
%{"items" => [1, nil]}
```

For application JSON (outside the portable codec domain), `Formata.JSON`
also supports exact number conversion, ordered configuration edits, and
pretty output of Elixir values:

```elixir
# Decimal is supplied by your application; Formata has no runtime dependencies.
{:ok, %{"amount" => amount}} =
  Formata.JSON.decode(~s({"amount":0.1234567890123456789}), floats: &Decimal.new/1)
Decimal.to_string(amount) # "0.1234567890123456789"

config = Formata.JSON.decode!(~s({"z":1,"a":2}), objects: :ordered_objects)
updated = put_in(config["a"], 3)
Formata.JSON.encode!(updated) # ~s({"z":1,"a":3})
Formata.JSON.encode!(%{status: :ok}, pretty: true) # "{\n  \"status\": \"ok\"\n}"
```

The float callback receives the original token, including exponent spelling
and trailing zeros; integers remain integers. Callback exceptions propagate.
Ordered decoding returns `Formata.JSON.OrderedObject` recursively. It supports
`Access` and `Enumerable`; editing an existing key or removing a key preserves
the order of unrelated fields. Encoding supports ordered objects nested in
maps, lists, and structs implementing `JSON.Encoder`.

`decode/2` returns `{:ok, data}` or `{:error, [Formata.Error.t()]}`;
`decode!/2` raises the first error. Both reject duplicate keys, including
escaped equivalents, with `:parse` / `:duplicate_key` and the object's path.
Unknown options and invalid option values produce `:unsupported` /
`:invalid_option`. Use `floats: &Decimal.new/1`, rather than `:decimals`.
Both encoders accept only the boolean `:pretty` option (default `false`);
invalid options raise `Formata.Error`, and unsupported values retain Elixir
JSON's encoding exceptions. `Formata.decode/3` and `Formata.encode/3` keep
their portable domain and options.

## XML documents and streaming

See [XML APIs and resource limits](docs/xml-stability.md) for entry points,
upgrade notes, benchmarks and reproducible fuzz tests.

The native Elixir XML codec parses one XML 1.0 document into a
`Formata.XML.Document`. Each element has a resolved name, ordered attributes,
local namespace declarations, and ordered children. The tree keeps repeated
elements, mixed text, CDATA, comments, and processing instructions. Text and
attribute values stay strings, including leading zeroes.

Pass original XML bytes to the tree and streaming APIs, XSD or XSLT. UTF-8
is the default. UTF-16 uses a byte order mark. BOM-less UTF-16LE and
UTF-16BE require matching declarations, as do ISO-8859-1 and US-ASCII.
Decoded strings and regular XML output use UTF-8. See
[XML input encodings](docs/xml-stability.md#xml-input-encodings) for limits
and error positions.

```elixir
iex> xml = ~s(<feed xmlns="urn:items"><item id="007">a<b>b</b>c</item></feed>)
iex> {:ok, doc} = Formata.decode(xml, :xml)
iex> [item] = Formata.XML.children(doc, {"urn:items", "item"})
iex> Formata.XML.attribute(item, "id")
"007"
iex> Formata.XML.text(item)
"abc"
iex> Formata.encode(doc, :xml)
{:ok, ~s(<feed xmlns="urn:items"><item id="007">a<b>b</b>c</item></feed>)}
```

Select names by `{namespace_uri, local_name}` regardless of prefix. A string
selector matches an unqualified name with no namespace. The default namespace
applies only to elements. Encoding accepts a document or a self-contained
root element. XML whitespace normalization applies. Quote style, entity
spelling, empty-tag syntax, and spacing outside the root may change.

For [XML Schema](#xml-schema) validation, pass the document directly to
`Formata.validate/3`. For native business rules, project the fields you need
into a map. For JSON interchange use the explicit, reversible
`Formata.XML.Mapping` representation.

```elixir
iex> {:ok, json} = Formata.convert("<r>a<b/>c</r>", :xml, :json, transforms: [&Formata.XML.to_map/1])
iex> Formata.convert(json, :json, :xml, transforms: [&Formata.XML.from_map/1])
{:ok, "<r>a<b/>c</r>"}
```

`Formata.XML.Stream.decode_stream/2` accepts an enumerable of binary chunks
and yields events. For manual control use `new/1`, `feed/2`, and `finish/1`.
Only a successful finish confirms a complete document. The streaming parser
retains the open element stack, the current unfinished token and any
enabled DTD declaration tables.

Per-call defaults are `max_bytes: 16_777_216`, `max_depth: 128` (root at
zero), `max_nodes: 100_000`, and `max_attributes: 256` per element, including
namespace declarations. The parser accepts the five predefined entities and
numeric character references. DOCTYPE is disabled by default.
XSD validation runs separately on a complete document or standalone element.

### Internal DTDs

Use `dtd: :internal` to process an internal subset while decoding XML.
`Formata.XML.DTD.parse/2` also accepts a standalone DOCTYPE declaration.
Formata expands internal general entities, applies attribute defaults and
records declared ID types for XPath and XSLT. The parsed declaration is
available as `document.doctype`. Serialization writes expanded XML and
omits the declaration.

This is a non-validating XML parser. External DTDs, external entities and
parameter entities remain disabled. See the [DTD guide](docs/xml-dtd.md)
for the supported grammar, resource limits and examples.

### Streaming XPath

Use `Formata.XML.Stream.xpath/3` to select nodes from binary chunks. Compile
a reusable plan with `Formata.XML.Stream.compile_xpath/2`. Forward paths can
filter on attributes or position and return elements, attributes or text.

```elixir
iex> chunks = ["<r><n id='1'/>", "<n id='2'/></r>"]
iex> for {:ok, attr} <- Formata.XML.Stream.xpath(chunks, "/r/n[2]/@id"), do: attr.value
["2"]
```

Handle terminal `{:error, errors}` entries before committing results. A
selected subtree stays in memory until its closing tag. Use
`result: :shallow` or select attributes for large records. See
[streaming XPath](docs/xml-streaming.md) for the supported subset, input
budgets and memory measurements.

### XPath queries

`Formata.XML.xpath/3` evaluates an XPath 1.0 expression on a decoded document
or element. Compile an expression once with `Formata.XML.XPath.compile/2` to
reuse it across documents. Bind a prefix in the query for namespaces declared
as the default in the XML.

```elixir
iex> xml = ~s(<feed xmlns="urn:items"><item n="1">one</item><item n="2">two</item></feed>)
iex> {:ok, doc} = Formata.XML.decode(xml)
iex> opts = [namespaces: %{"f" => "urn:items"}]
iex> {:ok, query} = Formata.XML.XPath.compile("//f:item[@n > 1]/text()", opts)
iex> Formata.XML.xpath(doc, query)
{:ok, ["two"]}
iex> Formata.XML.xpath(doc, "count(//f:item)", opts)
{:ok, 2.0}
```

Node-sets return lists in document order. Element and attribute matches are
structs, and text matches are strings. A scalar expression returns a single
value. For example, `//item[1]` selects the first matching child of each
parent, while `(//item)[1]` selects the first match in the whole document.

All 13 XPath 1.0 axes and 27 core functions are available. The `namespace`
axis returns `Formata.XML.XPath.Namespace` structs. `id()` recognizes `xml:id`
and any additional names supplied in `:id_attributes`. Bind runtime values
with `:variables` to reuse compiled queries without interpolating strings.

```elixir
iex> {:ok, doc} = Formata.XML.decode("<r><n xml:id='x'>42</n></r>")
iex> Formata.XML.xpath(doc, "number(id($key))", variables: %{"key" => "x"})
{:ok, 42.0}
```

For several queries on the same tree, call `Formata.XML.XPath.prepare/2`
once and pass the returned context to `Formata.XML.xpath/3`. The
[XPath guide](docs/xpath.md) covers index reuse, node-set variables,
resource limits and ID lookup. Extension functions are unsupported.

### XSLT transformations

`Formata.XML.transform/3` accepts an XML source followed by an XSLT 1.0
stylesheet. Compile once to reuse a stylesheet with different inputs and
parameters.

```elixir
iex> sheet = """
...> <xsl:stylesheet version="1.0" xmlns:xsl="http://www.w3.org/1999/XSL/Transform">
...>   <xsl:output omit-xml-declaration="yes"/>
...>   <xsl:param name="min" select="0"/>
...>   <xsl:template match="/">
...>     <names><xsl:apply-templates select="cart/item[@price &gt;= $min]"/></names>
...>   </xsl:template>
...>   <xsl:template match="item"><name><xsl:value-of select="."/></name></xsl:template>
...> </xsl:stylesheet>
...> """
iex> {:ok, program} = Formata.XML.XSLT.compile(sheet)
iex> source = ~s(<cart><item price="2">Tea</item><item price="5">Coffee</item></cart>)
iex> Formata.XML.transform(source, program, params: %{"min" => 3})
{:ok, "<names><name>Coffee</name></names>"}
```

Use `Formata.XML.XSLT.transform_to_document/3` to query or validate the
single-root XML result tree. For serialized output, use `xsl:output` with
`method="xml"`, `method="html"` or `method="text"`. An unqualified HTML root
can also select HTML automatically. Output defaults to UTF-8. Stylesheets can
also request UTF-16, ISO-8859-1 or US-ASCII. Compile with `compatibility: :xalan`
to opt into Xalan HTML layout, limited language-aware sorting and recovery
of some construction errors. Raw output requires a separate opt-in and
should only be used with trusted data.
Imports and includes require a caller-supplied resolver at compile time.
Stylesheets support keys, numbering, decimal formats, attribute sets and
namespace aliases. Use `on_message:` to receive `xsl:message` events and
`xsl:fallback` for unavailable extensions. Use `document()` to join XML
documents with per-document `key()` and `id()` lookups. Supply
`:document_resolver` at runtime to fetch additional data from a catalog.
Formata performs no implicit file or network access. Extensions remain disabled.
See the [XSLT guide](docs/xslt.md) for supported instructions and limits.

### Canonical XML

`Formata.XML.canonicalize/2` accepts XML bytes, a decoded document or a
standalone element. The default is inclusive Canonical XML 1.0 without
comments. Use `canonicalize_to_iodata/2` to avoid flattening the bytes.

```elixir
iex> xml = ~s(<r xmlns:p="urn:items" xml:lang="zh"><p:item b="2" a="1"/></r>)
iex> Formata.XML.canonicalize(xml, select: "/*/*")
{:ok, ~s(<p:item xmlns:p="urn:items" a="1" b="2" xml:lang="zh"></p:item>)}
iex> Formata.XML.canonicalize(xml, select: "/*/*", mode: :exclusive)
{:ok, ~s(<p:item xmlns:p="urn:items" a="1" b="2"></p:item>)}
```

Use `:select` on the original document to keep ancestor context. An XPath
string or compiled query must select exactly one element. Pass query options
through `:xpath_options`. Use `with_comments: true` to keep comments. In
exclusive mode, `inclusive_prefixes: ["#default", "p"]` can retain bindings
referenced only in text or attribute values.

See `Formata.XML.C14N` for limits and supported inputs. Ordinary
`Formata.XML.encode/2` retains the original attribute order and CDATA nodes.

## Codecs and value domains

The four value codecs below use ordinary Elixir terms. Document keys stay strings and
Formata never creates atoms from document content. An absent field is absent
from the map; an explicit null is `nil`.

| Value | Elixir | JSON | JSON5 | TOML | YAML |
| --- | --- | --- | --- | --- | --- |
| null | `nil` | yes | yes | no (rejected) | yes |
| boolean, integer, string | as is | yes | yes | yes (64-bit integers) | yes |
| finite float | float | yes | yes | yes | yes |
| ±infinity, NaN | `:infinity`, `:negative_infinity`, `:nan` | no | yes | yes | yes |
| list | list | yes | yes | yes (arrays, arrays of tables) | yes |
| map | string keys | yes | yes | yes (tables) | yes (also integer/boolean keys) |
| date / time / local date-time / offset date-time | `Date`, `Time`, `NaiveDateTime`, `DateTime` | no | no | yes | no (decode as strings) |
| scalar root | | yes | yes | no (root must be a table) | yes |

Policies:

* **Duplicate keys** are rejected by each value decoder, compared after unescaping
  (`:duplicate_key`, or the TOML decoder's syntax error).
* **YAML** is single-document: multiple documents are rejected
  (`:multiple_documents`); an empty stream/document decodes to `nil`, and
  `{}` remains a map. Plain implicit `<<` keys are rejected as a merge
  convention; quoted `"<<"` and explicitly tagged `!!str <<` are ordinary
  string keys. Anchors/aliases are expanded within per-call limits. Comments,
  formatting, anchors, and key order are discarded during YAML decoding.
* **Encoding** rejects every value outside the target's domain with an
  `:encode` error and its path (`:unrepresentable`, `:invalid_key`,
  `:invalid_root`, `:out_of_range`). Nothing is dropped, stringified, replaced,
  or rounded implicitly. YAML output is decoded again and compared; a mismatch
  is `:roundtrip_mismatch`.
* **Explicit transformations** in `Formata.Transform`: `drop_nils/1`,
  `replace_nils/2`, `temporal_to_iso8601/1`, `special_floats_to_strings/1`,
  `stringify_keys/1`, and `apply_all/2` (used by `convert/4`'s `:transforms`).
* **Conversion** goes straight from decoded Elixir values to the target
  encoder; JSON is not used as an intermediate format. To validate native
  date/time values with JSON Schema, convert them explicitly first
  (`temporal_to_iso8601/1`); otherwise validation reports `:non_json_value`.

TOML is decoded by `Formata.TOML` and encoded by `Formata.Codec.TOML.Encoder`
(TOML 1.0.0). Both are checked against the TOML 1.0.0 cases of the official
`toml-test` suite: the decoder accepts all 208 valid documents with the
expected values and rejects all 509 invalid ones, and every value from the
valid cases is encoded and parsed again by `Formata.TOML` and by Python's
`tomllib` as an independent parser.

Date-times require `T`, `t`, or exactly one ASCII space between date and time.
Fractional seconds retain up to six digits (microseconds); additional digits
are truncated. Comments cannot stand in for an assignment's value. Arrays
may contain comments and newlines, including when used inside inline tables;
inline tables also permit newlines within multiline string values. Encoding
requires valid UTF-8 keys at every nesting level; invalid keys report
`:encode` / `:invalid_key`, the containing map's path, and `details.key`.
See the [TOML correctness review](docs/toml-correctness-review.md) for boundary
coverage and the separate status of the original upstream issues.

YAML defaults to the YAML 1.2 core schema: timestamp-like scalars stay strings,
and incomplete integers such as `+`, `0x`, and `0o` stay strings. An explicit
`%YAML 1.1` directive selects the vendored YAML 1.1 resolution rules instead;
for example, `yes` is then a boolean and `012` is octal. Decoder scalar keys
retain their types (including null and floats); sequence and mapping keys
are explicitly unsupported. Encoder keys remain limited to strings,
integers, and booleans. Neither direction creates atoms from input.

Both YAML operations accept `max_depth: 128` and `max_nodes: 100_000` by
default. Depth counts the root as zero and includes mapping keys and values.
The node budget counts the expanded tree, including every repeated alias
occurrence, mapping key, and value. Limits are checked before alias
materialization and apply to encoder input and its mandatory round-trip
verification. See `Formata.Codec.YAML` and the
[YAML correctness review](docs/yaml-correctness-review.md) for exact errors,
version/profile decisions, and validation evidence.

## Errors

`%Formata.Error{}` fields: `kind` (`:parse`, `:encode`, `:schema`,
`:validation`, `:transform`, `:unsupported`), a stable `code`, `message`,
`backend`, `format`, `path` (data path), `schema_path`, `location` (only when
the backend reports line/column/offset), `details`, and the original `cause`.
`Exception.message/1` prefixes the path:

```elixir
iex> {:error, [error]} = Formata.decode(~s({"a": 1, "a": 2}), :json)
iex> Exception.message(error)
"duplicate object key \"a\""
iex> {:error, [error]} = Formata.encode(%{"a" => %{"b" => nil}}, :toml)
iex> Exception.message(error)
"at /a/b: null values cannot be represented"
```

## Known limitations

* TOML offset date-times are normalized to UTC `DateTime` values; the
  original offset is not kept.
* Native schemas treat an explicit `nil` like an absent field.
* Native `{:oneof, ...}` is "first matching branch"; JSON Schema `oneOf` is
  exclusive.
* Unknown-field rejection is not available for native keyword-list schemas.
* YAML timestamps decode as strings; YAML encoding rejects date/time values.
* JSON5: the sign of `NaN` is not kept, and the integer `-0` decodes as `0`
  (`-0.0` stays a negative-zero float). Unpaired `\u` surrogate escapes are
  rejected because Elixir strings are UTF-8. Identifier characters are
  classified with the Unicode tables of the runtime's PCRE library.
* `Formata.Codec.JSON.Stream` handles one JSON document (no JSON5, no JSON
  Lines). Its error columns count Unicode code points, while `Formata.decode/3`
  counts graphemes; byte offsets are the same. On complete input it is
  about 2–4× slower than `Formata.decode/3`; use it for input that arrives
  incrementally (measurements in `docs/design.md`).
* With `format_assertion: true`, `hostname`, `email`, `idn-hostname`, and
  `idn-email` values that contain an A-label (`xn--...`) or a non-ASCII label
  cannot be checked without the IDNA2008 tables. Validation returns a single
  `:unsupported` / `:unsupported_format` error for them (never a pass or a
  `:format` failure, and not invertible by `not`/`anyOf`/`oneOf`/`if`). Plain
  ASCII names are fully checked.
* Format assertion has known gaps outside the required JSON Schema test suite:
  some edge cases of `email` (quoted local parts, `ipv6:` literals) and
  `uri-template` (malformed `%` escapes, spaces, DEL) are judged incorrectly.

## Documentation

* [Design notes](docs/design.md): contracts, forked backends, and decisions.
* [Release procedure](docs/release.md).
* [Changelog](CHANGELOG.md), [third-party notices](NOTICE.md).

## License

Formata's own code is MIT (see [LICENSE](LICENSE)). The forked backends keep
their original licenses (MIT, Apache-2.0, BSD-2-Clause); see
[NOTICE.md](NOTICE.md) and [LICENSES/](https://github.com/gsmlg-dev/formata/tree/main/LICENSES).
