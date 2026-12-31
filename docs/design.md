# Formata design notes

## Scope

One Mix library and one Hex package (`formata`, namespace `Formata`) with no
runtime dependencies. It combines maintained forks of existing packages
with native implementations such as the XML tools. Each schema backend owns
its compiled representation. Validation uses immutable values and requires
no processes or global caches.

| Module | Responsibility |
| --- | --- |
| `Formata` | Public entry points: `decode/3`, `encode/3`, `convert/4`, `validate/3`, `cast/3` |
| `Formata.Codec` | Codec behaviour, format lookup, shared value-domain checks |
| `Formata.Codec.JSON` / `.JSON5` / `.TOML` / `.YAML` / `.XML` | Format adapters |
| `Formata.XML` / `.Stream` | Native XML tree codec, incremental events and streaming XPath |
| `Formata.XML.Query` / `.Mapping` | Expanded-name selectors and explicit JSON-compatible projection |
| `Formata.XML.XPath` | XPath expression compilation and evaluation on XML trees |
| `Formata.XML.XSLT` | XSLT stylesheet compilation and transformation into XML, HTML or text |
| `Formata.XML.C14N` | Canonical UTF-8 serialization of whole documents and selected subtrees |
| `Formata.Codec.JSON.Stream` | Incremental single-document JSON parser (events) |
| `Formata.Codec.JSON5` parser (internal `JSON5.Parser`) | JSON5 1.0.0 parser |
| `Formata.Codec.TOML.Encoder` | Focused TOML 1.0.0 encoder |
| `Formata.Schema` | `compile/3`, `check/3`, compiled-schema struct |
| `Formata.Schema.Native` | `Formata.NativeSchema` adapter, pure-validation preflight, casting |
| `Formata.Schema.JSONSchema` | `Formata.JSONSchema` adapter |
| `Formata.Schema.XMLInference` | Infer XSD documents from XML samples |
| `Formata.Schema.XMLSchema` | Native XSD 1.0 subset compiler and XML tree validator |
| `Formata.JSON` | Application/Phoenix/Plug JSON (strict decode, exact float callbacks, ordered objects, `JSON.Encoder`, pretty output) |
| `Formata.ImageInfo` | Detect image formats and read MIME types, variants, and dimensions from binaries |
| `Formata.Transform` | Explicit data transformations |
| `Formata.Error` | Structured errors |

## Contracts

* Argument order is data first: `decode(input, format, opts)`,
  `encode(data, format, opts)`, `convert(input, from, to, opts)`,
  `validate(data, schema, opts)`, `cast(data, schema, opts)`,
  `Schema.compile(kind, definition, opts)`.
* Producing operations return `{:ok, result}`; `validate/3` and
  `Schema.check/3` return `:ok`.
* Expected failures return `{:error, [%Formata.Error{}, ...]}` (non-empty).
  Error kinds: `:parse`, `:encode`, `:schema`, `:validation`, `:transform`,
  `:unsupported`. Programming errors (wrong argument types, unknown compile
  options) raise.
* `location` is set only from backend data (`Formata.JSON.Backend` byte offsets, `Formata.TOML`
  line/column in messages, yamerl line/column, XML offset and line/column).
* `validate/3` requires a compiled schema; compiling is never repeated per call.

## Forked backends

The backends were published packages; they are now forked into this
repository, renamed into the `Formata` namespace (so a consumer can still use
the originals side by side), and maintained here. Upstream test suites are
ported alongside the corresponding module tests under `test/formata/`, with
helpers under `test/support/formata/`. Fixtures are grouped by backend under
`test/fixtures/`. Provenance, licenses, and the common fork-time modifications
are in `NOTICE.md`.

| Upstream | Version | Fork | Use |
| --- | --- | --- | --- |
| `jason` | 1.4.5 | `Formata.JSON.Backend` | JSON decode (`objects: :ordered_objects` for duplicate detection) and encode |
| `gsmlg_toml` | 1.0.0 | `Formata.TOML` | TOML decode |
| `yaml_elixir` | 2.12.2 | `Formata.YAML.Reader` | YAML decode (`read_all_from_string/2`) |
| `yamerl` | 0.10.0 | `formata_yaml*` (Erlang) | Detailed node tree for duplicate keys, merge keys, null roots |
| `ymlr` | 5.1.6 | `Formata.YAML.Writer` | YAML encode |
| `backplane_schema` | 1.10.76 | `Formata.NativeSchema` | Native schemas (public vocabulary) |
| `backplane_json_schema` | 1.10.76 | `Formata.JSONSchema` | JSON Schema compile/validate |
| `ex_json_pointer` | 0.9.0 | `Formata.JSONPointer` | JSON Pointer for the JSON Schema backend |
| `ex_image_info` | 1.0.0 | `Formata.ImageInfo` | Image signature and metadata inspection |

Fork rules: no compile-time optional integrations (their presence would depend
on the consumer's dependency tree), no application environment, no processes.
The minimum Elixir is 1.18 (built-in `JSON`, used by the JSON Schema fork);
CI tests Elixir 1.18 and 1.20.

## Audit findings and decisions

### `Formata.NativeSchema.validate/3` transforms

It applies defaults, coercions and transforms, and in strict mode drops
undeclared fields and re-keys output by schema keys; permissive mode leaves
the input keys and writes updated values under the data's own key (fork fix
for gsmlg-opt/backplane#171, which duplicated them under atom keys). There is
no pure mode and no reject-unknown mode.

Decision: pure validation uses a *plan*, a rewritten definition that only
adds checks:

* A preflight walks the definition and every reachable `{:ref, {Mod, name}}`
  target and rejects `default`, `transform`, `encode`, `coerce`, and
  `{:dependent, callback}` with `:unsupported` errors and schema paths.
* `{:custom, v}` validators are wrapped so a result other than `:ok`/error is
  a `:non_pure_custom` error. Without this, the native engine accepts
  `{:enum, choices, type: {:custom, fn -> {:ok, changed} end}}` by checking the
  changed value.
* References become lazily expanded `{:dependent, fun}` nodes so the wrapping
  also applies inside referenced (including recursive) definitions.
* `unknown: :reject` wraps each map schema as
  `{:schema, map, {:additional_keys, {:custom, reject}}}`, keeping the check in
  the native engine; Formata expands the resulting error to one
  `:unknown_field` error per undeclared key.
* The plan runs in permissive mode; its output is discarded.

`cast/3` runs the original definition (strict mode for `:strip`, the reject
plan in strict mode for `:reject`, permissive mode for `:allow`, keeping the
input keys; a field added by a default uses the schema key). Coercion to `:atom!`
is refused because it calls `String.to_atom/1` on input.

### JSON Schema

Ordinary JSON Schema validation goes directly to the JSON Schema backend,
without conversion. Explicit interchange is available through
`Formata.Schema.Native.to_json_schema/2` and `from_json_schema/2`: wire export
uses `anyOf` for native unions and requires explicit opt-in to omit custom
validators; the conservative importer rejects `oneOf` and constraints it
cannot represent. Native absent/nil and unknown-field semantics still apply
to imported definitions. The old fork conversion entry points remain private.

* Dialects: Draft 7 and 2020-12 via `$schema` or `dialect:`; conflicts are
  backend `:draft_conflict` errors (`:dialect_conflict`). An unrecognized
  `$schema` without `dialect:` or `:loader` is rejected, because its
  vocabularies cannot be known.
* `format`: annotation by default, including without `$schema` (fork fix for
  gsmlg-opt/backplane#170: the default vocabularies are the standard 2020-12
  set, without format-assertion). Values that need the IDNA2008 tables
  (A-labels, non-ASCII labels in `hostname`/`email`/`idn-*`) stop validation
  with `:indeterminate_format`, reported as `:unsupported` /
  `:unsupported_format`; it cannot be inverted by `not`/`anyOf`/`oneOf`/`if`.
* `multipleOf` uses exact decimal arithmetic on integers (no `Decimal`, no
  float quotient); it never raises on data.
* References: local only unless a `:loader` is passed. Unresolvable refs are
  backend validation errors that Formata reports as `:schema` /
  `:unresolved_ref`.
* Compilation validates keyword shapes against the bundled meta-schema.
  `Formata.Schema.JSONSchema.check_document/2` exposes document checking;
  `preflight/2` additionally audits every reference in schema locations,
  including unused branches/definitions. It reuses the backend URI, pointer
  and resource-context helpers, retains recursive references without
  expansion, rejects ambiguous IDs/anchors, bounds input/loaded resources,
  and captures explicit loaded documents in an immutable loader closure.
  Annotation values are not scanned as schemas unless selected by a pointer.
* `validate/3` accepts no options, so nothing can override
  `additionalProperties` / `unevaluatedProperties`.
* Data must be in the JSON data model; other terms are `:non_json_value`.
* Error messages: `format_error/1` is called without the path because
  `Formata.Error` renders it (the backend's path rendering, #172, is fixed in
  the fork).
* Opaque base URIs (`urn:...`) resolve relative references per RFC 3986 on
  every supported Elixir version (Elixir < 1.20's `URI.merge/2` requires a
  host).

### XML Schema

`Formata.Schema.compile(:xml_schema, source, opts)` builds an immutable
`:xsd_1_0` schema. A caller-supplied resolver provides documents for
`xs:include`, `xs:import` and `xs:redefine` during compilation. The compiler
caches the source by URI or, for an import without a location, by namespace.
Each effective namespace gets its own set of declarations. A schema
without a target namespace can be included in multiple namespaces. Cyclic
includes terminate because the compiler marks each pair before visiting
its dependencies.

An application can provide trusted `:schema_locations` pairs to supply
missing namespaces through the same resolver. Instances cannot trigger
resolution. A resolver can explicitly return `:unavailable` for a missing
resource. Missing declarations are still errors, and a redefinition with
replacements always requires its source.

Redefinitions are applied in dependency order. The previous definition
receives a private name so that only the replacement's derivation step
or single group self-reference can select it. All other references see
the replacement. Independent conflicting replacements fail compilation.

The compiler registers elements, attributes, groups, notations and types
by expanded name. It checks unused declarations and keeps
recursive elements as symbolic links. Anonymous complex types at element
boundaries are compiled after the surrounding groups and types have
been registered. Cycles in group references or type
derivation fail compilation. The validator checks the actual type against
the declared type, its derivation chain and blocked methods.

Complex types use `sequence`, `choice` and `all` with occurrence bounds.
The compiler checks for ambiguity between element and wildcard positions
and stores repetition bounds without expanding them. Namespace wildcards
use symbolic sets. A restriction can narrow a wildcard or require stricter
validation. An extension can combine inherited and local attribute sets.

When a schema declares a substitution group, the compiler first resolves
affiliations and checks type derivation against each head's `final`. It
then indexes permitted concrete members at each global reference, applying
the head's `block` across transitive affiliations. Ambiguity checks include
member names. In `xs:all` the entire group shares a single position.
The compiler charges affiliation chains and expanded member sets against
the depth and component limits.

For identity constraints, the validator builds a temporary view of typed
values including defaulted attributes. Per-element key tables are built
before checking references, so document order does not constrain references.
ID and IDREF checks span the document. No per-instance state survives a
validation call. ENTITY and ENTITIES checks use caller-supplied names in
`:unparsed_entities`. The compiled schema retains neither that set nor
the resolver.

Simple types separate lexical checks from value comparisons. For example,
an integer fixed at `7` accepts `007` and retains the original text. Integer
and decimal bounds are exact. QName and NOTATION comparisons use expanded
names, including in enumerations, fixed values and identity constraints.
The schema supplies the namespace bindings for facet values. The instance
supplies the bindings for lexical values, including element default text
when an element is empty. NOTATION requires enumerated, declared names.
Public and system identifiers are metadata only.

Patterns in one restriction are alternatives. Successive restrictions
must all match. Lists measure length in items,
binary types in octets, and strings in Unicode code points. A union tries
members in declaration order. The XSD name types and pattern
escapes use the XML 1.0 Second Edition ranges referenced by
[XSD 1.0 Part 2](https://www.w3.org/TR/xmlschema-2/). The underlying XML
parser retains its Fifth Edition rules. Block escapes use Unicode 15.1
ranges with historical XSD names and endpoints, including both ranges
of `IsSpecials`. General categories use the runtime Unicode tables by default.
Compiling with `lexical_mode: :legacy` switches to Unicode 3.2 categories,
permits selected historical pattern forms and accepts `--MM--` for gMonth.
This option does not change resource resolution or root validation.
Validation never mutates the tree or inserts defaults. An explicit
resolver can supply built-in declarations for the XML namespace. Model
group references are expanded in the containing type before checking for
ambiguous particles. A union can include `xs:anySimpleType`, but a list
cannot use such a union for its items.

XML input limits apply to both schemas and instances. Compilation defaults
to `max_documents: 64`, `max_components: 100_000` and `max_derivation_depth: 64`.
The byte budget is cumulative across the document graph. Validation
defaults to `max_operations: 2_000_000`. Simple types also bound expansion
to 256 units, lists to 65,536 items, and each pattern to 4,096 source bytes.
Exhausting a limit returns `:limit_exceeded`, including inside a union.

Run `mix test test/formata/schema/xml_schema` for the local conformance
fixtures, datatype checks and pattern tests. The optional
[W3C regression checks](xsd-conformance.md) run offline from a pinned archive.

### XML Schema inference

[XML inference](xml-inference.md) merges expanded names at the same path.
It computes an ordering from sibling precedence, emits named types as XML
nodes, compiles the result with the native XSD compiler and revalidates
each sample. Inconsistent sibling order can require a less restrictive
model. Only the root namespace and unqualified application names are supported.

### Codecs

* JSON: `Formata.JSON.Backend` silently keeps the last duplicate key; Formata decodes ordered
  objects and rejects duplicates.
* TOML: `gsmlg_toml` had no encoder, so Formata ships its own. The forked
  decoder had four bugs found by toml-test (gsmlg-dev/gsmlg_umbrella#13 offset
  sign, #14 empty array-of-tables elements, #15 `true`/`false` keys, #16 local
  date-time in arrays) plus many more exposed by the invalid suite (lexer
  escapes, table redefinition rules, inline tables, crashes on invalid UTF-8);
  all are fixed. The decoder passes the full toml-test 1.0.0 suite (208 valid,
  509 invalid); encoder output is also checked with Python's `tomllib`.
  The [correctness review](toml-correctness-review.md) records subsequent
  assignment/comment, numeric underscore, date-time separator, and UTF-8
  encoding-key fixes, with deterministic boundary coverage. Historical
  upstream issue state is independent of fixes maintained in this fork.
* YAML: the facade uses one detailed parse preserving duplicate entries and
  source scalar metadata. Constructor/parser limits bound pending nesting
  and expanded aliases before a fused validation/conversion pass creates
  maps. Plain implicit merge keys and complex keys are explicitly rejected;
  quoted/string-tagged `<<` is preserved. Scalar key types remain distinct.
  The emitter quotes implicit numeric lookalikes and uses YAML escaping when
  block scalar normalization would alter a string. Every output is still
  decoded and compared, with the caller's limits. See the
  [YAML review](yaml-correctness-review.md) for accounting, schema decisions,
  independent checks and the pinned official fixture selection.
* JSON decode options (`comments`, `trailing_commas`): see "JSON extensions"
  below.
* Special floats use the atoms produced by `Formata.TOML`
  (`:infinity`, `:negative_infinity`, `:nan`); YAML's `:"+inf"`/`:"-inf"` are
  normalized to them and converted back for `Formata.YAML.Writer`.

### XML

The XML 1.0 parser is implemented in Elixir. The input decoder recognizes
the BOM or the initial bytes of a UTF-16 declaration. UTF-8 goes directly
to the lexer. For ASCII-compatible input, the declaration parser selects
the decoder before processing the rest of the same chunk. Conversion uses
blocks of at most 8 KiB of new input and carries up to three unfinished
bytes. The parser measures the original width of validated token prefixes
for byte offsets without storing a per-character index.

One lexer recognizes token boundaries across arbitrary chunks, including
splits in UTF-8 characters, quoted attributes and multi-byte delimiters. A single parser checks document
order, name bindings, references, and budgets. The document builder folds
events into ordered children. The streaming API returns events directly and
can stop its producer on errors or early termination.

Namespaces are resolved once the entire start tag is available. Local
declarations are stored separately from ordinary attributes, and the parent
scope is restored after each close. The encoder repeats name resolution to
catch hand-built trees whose bindings would change on serialization. External
resource lookup is disabled. Names remain
binaries. Errors use zero-based original byte offsets and one-based lines and
Unicode code point columns. CRLF counts as one line break.

The tree is the XML data model. [XML Schema](#xml-schema) validation operates
directly on that tree. Explicit projections maintain child order even with
repeated names, text, CDATA, and comments. Business schemas operate on fields
chosen by the caller. The codec does not preserve the lexical spelling of
the original byte stream.

The [internal DTD profile](xml-dtd.md) is disabled by default. The lexer
frames the whole DOCTYPE with separate states for literals, comments and
processing instructions. The grammar builds an ordered declaration AST.
Immutable tables hold effective definitions and expansion counters.
Entity markup reuses the XML lexer, parser and namespace stack. Each
replacement has its own element-depth boundary. Default attributes are
resolved in declaration order and supplied before namespace expansion.

#### Reproducing the XML checks

`mix test test/formata/xml test/formata/codec/xml_test.exs` covers the public
codec, streaming, namespace rules, structural round trips, and independent
checks with Python's standard XML parser. The tests use local fixtures only.

For the optional [W3C XML test suite](https://www.w3.org/XML/Test/), run
the following commands in a checkout with Python 3 and Mix available.

```sh
curl -fsSLO https://www.w3.org/XML/Test/xmlts20130923.tar.gz
MIX_ENV=test python3 scripts/check_xml_conformance.py xmlts20130923.tar.gz
```

The script verifies the archive SHA-256, selects XML 1.0 Fifth Edition cases
from ten catalogs, and excludes cases requiring DTDs, entity files, or
namespace-unaware processing. The profile contains 70 well-formed and 242
malformed inputs, including UTF-16 and BOM conflicts. Each is tested whole and
byte by byte. Accepted documents must also survive encoding and reparsing
with the same tree. This is a scoped regression check, not a full XML
conformance claim.

### Streaming XPath

The [streaming evaluator](xml-streaming.md) reuses the XPath parser and
compiles forward steps into a plan. Each open element carries the active
steps and positional counters. Predicates run on a temporary index of
the candidate and its attributes. Subtree capture reuses nested matches
and releases completed siblings. Unsupported queries fail before reading
input. The streaming API never silently loads the full tree.

### XPath

`Formata.XML.XPath` implements [XPath 1.0](https://www.w3.org/TR/1999/REC-xpath-19991116/).
The lexer and precedence parser produce an immutable expression. Compilation
resolves prefix bindings once and checks function arity. Document names and
expression identifiers stay binaries. Direct evaluation builds a private index of
document-order positions, parent links, previous siblings and subtree bounds.
This gives equal-looking siblings distinct identities without modifying the
XML structs. The XPath view merges adjacent text and CDATA and omits empty
text. Selecting an element returns its original AST with CDATA intact.

`Formata.XML.XPath.prepare/2` retains this index, the tree and the ID table
in an immutable context. Each query starts with fresh variables and counters.
A query can lower the limits imposed by the context. Direct descendant scans
skip overlapping subtrees when the step has no predicates. A leading literal
`[1]` can stop at the first match in axis order.

Step predicates apply to each context separately in axis order. A reverse
axis therefore counts from the nearest node. The evaluator orders and
deduplicates by position after each step. Parenthesized filters operate on
that combined result. Node-set comparisons have existential semantics.
Equality uses set membership and relational operators use extrema to avoid
constructing a Cartesian product. Every nested evaluation consumes the same
per-call operation budget.

Namespace nodes appear before attributes in the index. Each element gets
a distinct occurrence for every in-scope binding. Direct queries omit these
entries when the namespace axis is unused. Prepared contexts include them
by default. Pass `namespace_nodes: false` to omit them and reject queries
that need this axis. The `id()` lookup uses `xml:id`
plus caller-declared ID attribute names and the complete document's
internal ID declarations when present.
Variable references are resolved by expanded name. A compiled query used
as a binding shares the index and operation budget with the main expression.
Raw lists of nodes are ambiguous for repeated identical siblings, so callers
bind node-sets via compiled selectors. Extension functions are unsupported.

Compilation reports the original byte offset and
line and column of a syntax error. Evaluation reports type and resource
errors through the regular `Formata.Error` contract.

Run `mix test test/formata/xml/xpath_test.exs test/formata/xml/xpath` to
check both compilation and evaluation. The optional independent comparison
uses Python with `lxml` installed. Set `FORMATA_XPATH_REFERENCE_PYTHON` to
that interpreter to include it. The library has no Python runtime dependency.

### XSLT

`Formata.XML.XSLT` compiles each stylesheet into an immutable program.
Each module starts with its own namespace and extension bindings.
Literal stylesheets compile to a root template. Unavailable instructions
retain only their direct fallback sequences. Decimal formats are indexed
by expanded name and namespace aliases by source URI and import rank.
XPath expressions use the namespace scope at the instruction that declares
them. The compiler splits union patterns into branches so each has its own
priority. For each source document the runtime builds one XPath index and
evaluates each match pattern once. Each imported module receives a postorder
rank. A table keyed by mode and node occurrence stores the winning template
for each rank. `xsl:apply-imports` restricts dispatch to the current module's
import subtree. Key tables are built on the first lookup in each document.
The runtime tracks key associations and distinct value bytes separately. Stylesheets
that neither copy nodes nor query the namespace axis skip materializing
namespace nodes in the source index. See the [XML performance guide](xml-stability.md). Built-in rules handle unmatched nodes.

For `document()`, each compiled call records the declaring module and
the effective base URI. The compiler retains the original module trees only
for stylesheets that can query documents. At runtime each tree has its own
XPath tuple and ID table. Disjoint integer ranges preserve occurrence
identity and first-load order across trees. Local axis walks stay within
one tuple. A transformation threads the latest index through nested XPath
evaluations, together with the cache, match tables and resource counters.
The primary source is first. A secondary tree acquires a match table on
its first template dispatch. No lookup modifies the compiled stylesheet.

Named calls, template applications and iteration carry an explicit dynamic
context. Global bindings are shared within one transformation. A template
gets its own parameter and local bindings. Sorting computes all keys with
the original node positions before updating the iteration context. A
result tree fragment retains its nodes for copying and its text for XPath.

The result builder accumulates namespace bindings and attributes before
children. The document API and XML method share the XML encoder. CDATA,
indentation and the external document type identifier are serialization
settings. They leave the result tree unchanged and count toward its byte limit.
HTML and text serialize directly from ordered result nodes, counting output
bytes as they go. For single-byte encodings, the serializer emits numeric
references in eligible character data before transcoding. The final byte
limit includes any UTF-16 byte-order mark. A compiled stylesheet fixes
its compatibility profile and its separate permission for disabling
escaping. An escaping hint survives copying a fragment but disappears
on string conversion and never appears in the public document tree.
The runtime shares one operation budget across all
XPath evaluations and template calls. Resolution of includes and
imports happens only through the caller's compile-time catalog. Additional
data uses a separate runtime callback. Both paths use the same URI
resolution code. See the [XSLT guide](xslt.md) for the supported subset.

### Canonical XML

`Formata.XML.C14N` supports the full document and single-element subtree
cases of [Canonical XML 1.0](https://www.w3.org/TR/2001/REC-xml-c14n-20010315/)
and [Exclusive XML Canonicalization 1.0](https://www.w3.org/TR/xml-exc-c14n/),
on the expanded XML tree. It does not implement arbitrary
node-set transforms, Canonical XML 1.1, or XML signatures.

The normal and canonical writers share structural validation, namespace
resolution, chunked escaping and byte accounting. Canonical mode tracks
source bindings separately from bindings written to the nearest output
ancestor. Exclusive rendering can defer declarations and default resets
until a name needs them. Namespace declarations are sorted by prefix,
then attributes by namespace URI and local name. Prefixes are preserved.
Omitted comments still undergo validation and consume a node slot.

XPath selection uses the occurrence index to recover the actual ancestor
chain, even for structurally identical matches. Inclusive rendering merges
in-scope bindings and the nearest inherited `xml:*` attributes at the subtree
root. Exclusive rendering can retain additional bindings through its prefix
list. A bare element has no ancestor information. Relative namespace URIs
are rejected throughout the source document, including unselected branches.

Run `mix test test/formata/xml/c14n_test.exs test/formata/xml/c14n_conformance_test.exs`
for byte-level reference vectors, repeat canonicalization, selection, limits
and error handling. The reference bytes are checked in, so these tests need
no external parser.

### JSON extensions (comments, trailing commas)

* The extensions live in the `Formata.JSON.Backend` decoder, not in a pre-pass. A
  `/` clause was added to every bytecase position that accepts whitespace
  (`value`, `array`, `object`, `key`, `terminate`); it consumes a `//` or
  `/* */` comment when `comments` is set and is an error otherwise. Comments
  therefore cannot appear inside strings, numbers, or literals, and byte
  offsets in errors stay those of the original input. Comment text must be
  valid UTF-8; block comments do not nest.
* Trailing commas reuse the decoder's stacks: after a comma the array/object
  accumulator is non-empty, so `]`/`}` in value/key position closes the
  container only when the accumulator is non-empty and `trailing_commas` is
  set. Empty slots never reach that state and stay errors.
* With both options `false` (the default) the decoder takes exactly the
  previous paths; the new clauses only replace the generic error clause for
  `/`.
* The `:json` codec's `decode/2` used to ignore its options. It now validates
  them (`:unsupported` / `:invalid_option`), so callers that passed unknown
  options (also through `convert/4`'s `:decode`) get an error.
* There is no `:jsonc` codec: JSONC is a parsing mode of `:json`, and
  encoding is always strict JSON.

### Incremental JSON parser

`Formata.Codec.JSON.Stream` is a separate state machine
(the internal `Stream.Machine` module). The one-shot `Formata.JSON.Backend` decoder
was not reused: it is a recursive parse over one binary with no resumable
state, and making it resumable would slow the common path. Agreement is
enforced by differential tests instead (every two-way split, byte-by-byte
and random chunkings, strict and extended inputs).

* State: an immutable struct holding the options, the absolute
  offset/line/column of the next byte, the carried bytes, and a small record
  with the container stack (`{:array, index, path}`,
  `{:object, seen_keys, key_path, path}`), the grammar mode (expect
  value/key/colon/after-value/done), the depth, and the token in progress
  (string, number, or comment, with its pieces).
* Each `feed/2` scans `carry <> chunk` once. Indivisible units that are cut
  by the chunk end are not consumed but carried: a partial UTF-8 character
  (≤ 3 bytes), a `\uXXXX` escape or surrogate pair (≤ 11 bytes), a literal
  prefix (≤ 4 bytes), `/`, or the `*` of `*/`. Strings and numbers keep their
  pieces in the token; at the end of the feed, pieces that reference the
  chunk are copied (`:binary.copy/1`) so the state never keeps a chunk alive.
  On OTP 28+, slices of up to 64 bytes (including the carry) are already
  standalone binaries and are not copied again.
* Valid prefixes wait, invalid prefixes fail immediately: `tru`, `1e+`,
  `"\u00`, or a UTF-8 lead byte wait, while `trx`, `{"a" 1`, or an overlong
  UTF-8 lead (`E0 80`) fail at once. Numbers are emitted only when a byte
  that cannot continue them arrives, or at `finish/1`.
* Events are paths plus values, never partial values; `string_deltas`
  adds preview fragments for string values that contain only complete
  characters and escapes.
* Duplicate keys are detected per object from the set of keys seen so far,
  so memory grows with the number of keys of open objects as well as the
  depth.
* Limits (`max_depth` 1024, `max_document_bytes` 64 MiB, `max_token_bytes`
  8 MiB) return `:parse` / `:limit_exceeded` errors. The 1024-digit integer
  limit of `Formata.JSON.Backend` also applies.
* Error codes: `:syntax`, `:incomplete` (input ended early; reported by
  `finish/1`), `:duplicate_key`, `:limit_exceeded`. Acceptance always
  matches `Formata.decode/3`; codes and some offsets can differ because the
  stream reports the first problem in input order (for example a duplicate
  key before a later syntax error).
* `decode_stream/2` is a `Stream.resource/3` that pulls one chunk at a time
  through a suspended `Enumerable.reduce/3`, so the upstream is read only on
  demand and is halted after an error or when the consumer stops.

#### Performance

Profiled with `:tprof` (call time, call memory), process reductions, and GC
statistics; reproduced with `MIX_ENV=test mix run bench/json_stream.exs`.
The cost model is: one scan per byte, a fixed cost per `feed/2` call, and
the events themselves (each event carries its own path list).

Bottlenecks found in 0.2.0 and what changed in 0.2.1:

* **Position tracking (largest cost).** Every `feed/2` re-traversed the
  consumed bytes with a binary comprehension to count code points: 32% of
  the time and 45% of all allocated words at 4 KiB chunks. Positions are now
  advanced by a loop over 7-byte words (and 4-byte words for short chunks)
  using SWAR bit tricks on BEAM small integers: one mask for "all ASCII", the
  exact zero-byte test for "no newline", and a mask plus shift-and-add
  popcount for UTF-8 continuation bytes. Only words containing a newline are
  handled byte by byte, once. Columns still count code points.
* **A quadratic copy per number.** On each number terminator the scanner
  rebuilt `<<b, rest::bits>>`, which copies the rest of the chunk, so cost
  grew with chunk size times the number of numbers (1.19 µs per number in a
  396 KiB chunk versus 0.10 µs in 256-byte chunks). It now resumes through a
  sub-binary of the chunk. This is why large chunks were slower than 256-byte
  chunks.
* **Sub-binary allocation per token.** `dispatch` passed the remaining input
  under two names to a function that first matched on the grammar mode, so
  the compiler could not reuse the binary match context
  (`ERL_COMPILER_OPTIONS=bin_opt_info` reported "BINARY CREATED"). Each mode
  now has its own function whose first argument is the input.
* **State copies.** Each grammar transition copied the 15-field parser
  struct. Per-token state (mode, stack, depth, token) now lives in a 4-field
  record inside the struct, which is updated once per feed; string pieces
  and the decoded size are loop arguments, so escapes no longer rebuild the
  token.
* **Paths.** Event paths were rebuilt by walking the stack. Each frame now
  caches its container path, and a member's key path is shared by its `:key`
  and `:value` events.
* **Strings.** Unescaped ASCII is scanned eight bytes per step; a string
  made of a single run is detached without `iolist_to_binary/1`.
* Not bottlenecks: `settle` (≤ 3%) and the `decode_stream/2` adapter (≤ 10%
  over a manual `feed/2` loop at 1-byte chunks, about 0 for larger chunks).

Before (0.2.0) and after (0.2.1) on Elixir 1.20.4 / OTP 28, Apple M1 Max.
Median of 5–15 runs, each in a fresh process. `reductions` counts BEAM
reductions of the parsing process; `alloc (kw)` is the thousands of heap
words reclaimed by GC during the run (a proxy for allocation).

| workload | chunking | mode | chunks | before ms | after ms | speedup | before reductions | after reductions | before alloc (kw) | after alloc (kw) |
| --- | --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| structured (396 KiB) | whole document | events | 1 | 41.37 | 23.75 | 1.74x | 2399757 | 833024 | 8330 | 1886 |
| structured (396 KiB) | 65536-byte chunks | events | 7 | 50.73 | 16.00 | 3.17x | 2044166 | 832863 | 8900 | 2291 |
| structured (396 KiB) | 4096-byte chunks | events | 100 | 50.87 | 13.67 | 3.72x | 2851350 | 911517 | 8935 | 2310 |
| structured (396 KiB) | random 1-256 B chunks | events | 3216 | 22.33 | 10.54 | 2.12x | 1601358 | 839041 | 9637 | 2610 |
| structured (396 KiB) | random 1-16 B chunks | events | 47767 | 42.70 | 23.03 | 1.85x | 2842471 | 2120045 | 13814 | 5958 |
| structured (396 KiB) | 1-byte chunks | events | 406052 | 172.80 | 86.54 | 2.00x | 12967277 | 11777054 | 56546 | 34000 |
| pretty (143 KiB) | whole document | events | 1 | 6.97 | 4.08 | 1.71x | 429845 | 298037 | 1067 | 933 |
| pretty (143 KiB) | 4096-byte chunks | events | 36 | 6.70 | 4.90 | 1.37x | 420123 | 330781 | 1262 | 1056 |
| pretty (143 KiB) | random 1-16 B chunks | events | 17227 | 13.19 | 7.27 | 1.81x | 890695 | 716014 | 3928 | 2058 |
| llm_tool (7 KiB) | whole document | events | 1 | 0.26 | 0.13 | 2.00x | 19772 | 10683 | 98 | 16 |
| llm_tool (7 KiB) | whole document | events + string_deltas | 1 | 0.28 | 0.13 | 2.15x | 20507 | 10781 | 96 | 15 |
| llm_tool (7 KiB) | whole document | decode_stream | 1 | 0.27 | 0.13 | 2.08x | 20444 | 11459 | 99 | 16 |
| llm_tool (7 KiB) | random 1-256 B chunks | events | 51 | 0.38 | 0.17 | 2.24x | 21667 | 11913 | 114 | 25 |
| llm_tool (7 KiB) | random 1-256 B chunks | events + string_deltas | 51 | 0.38 | 0.18 | 2.11x | 22477 | 12175 | 114 | 24 |
| llm_tool (7 KiB) | random 1-256 B chunks | decode_stream | 51 | 0.37 | 0.16 | 2.31x | 22986 | 13217 | 113 | 26 |
| llm_tool (7 KiB) | random 1-16 B chunks | events | 860 | 0.79 | 0.48 | 1.65x | 46297 | 37220 | 199 | 90 |
| llm_tool (7 KiB) | random 1-16 B chunks | events + string_deltas | 860 | 0.81 | 0.45 | 1.80x | 50923 | 38949 | 209 | 92 |
| llm_tool (7 KiB) | random 1-16 B chunks | decode_stream | 860 | 0.84 | 0.49 | 1.71x | 54788 | 45851 | 214 | 106 |
| llm_tool (7 KiB) | 1-byte chunks | events | 7342 | 3.48 | 1.74 | 2.00x | 246833 | 223910 | 995 | 589 |
| llm_tool (7 KiB) | 1-byte chunks | events + string_deltas | 7342 | 3.61 | 1.71 | 2.11x | 278101 | 235873 | 1055 | 613 |
| llm_tool (7 KiB) | 1-byte chunks | decode_stream | 7342 | 3.71 | 1.82 | 2.04x | 313528 | 289800 | 1107 | 724 |
| long_string (332 KiB) | whole document | events | 1 | 11.65 | 4.46 | 2.61x | 927015 | 434182 | 4295 | 720 |
| long_string (332 KiB) | whole document | events + string_deltas | 1 | 12.74 | 4.33 | 2.94x | 981922 | 433392 | 4295 | 720 |
| long_string (332 KiB) | 4096-byte chunks | events | 84 | 11.21 | 3.96 | 2.83x | 990693 | 432461 | 4312 | 728 |
| long_string (332 KiB) | 4096-byte chunks | events + string_deltas | 84 | 11.18 | 3.95 | 2.83x | 992283 | 432418 | 4313 | 728 |
| long_string (332 KiB) | random 1-16 B chunks | events | 39982 | 31.20 | 15.41 | 2.02x | 2051745 | 1664263 | 8815 | 3946 |
| long_string (332 KiB) | random 1-16 B chunks | events + string_deltas | 39982 | 29.57 | 15.61 | 1.89x | 2214939 | 1734170 | 9106 | 4188 |
| escaped_unicode (89 KiB) | whole document | events | 1 | 3.02 | 1.31 | 2.31x | 395522 | 306685 | 1622 | 381 |
| escaped_unicode (89 KiB) | random 1-16 B chunks | events | 10877 | 9.43 | 5.12 | 1.84x | 746557 | 672068 | 2754 | 1406 |
| deep (3 KiB) | whole document | events | 1 | 9.10 | 3.13 | 2.91x | 863541 | 44979 | 96 | 23 |
| deep (3 KiB) | random 1-16 B chunks | events | 426 | 4.17 | 3.21 | 1.30x | 914253 | 52194 | 1739 | 54 |

Reference rows, same document, complete value without events (after):

| workload | chunking | decoder | ms |
| --- | --- | --- | ---: |
| structured (396 KiB) | whole document | `Formata.decode/3` | 6.4 |
| structured (396 KiB) | whole document | `:json.decode/1` | 3.1 |
| structured (396 KiB) | random 1-256 B chunks | `:json.decode_start/3` + `decode_continue/2` | 4.3 |
| llm_tool (7 KiB) | random 1-16 B chunks | `:json.decode_start/3` + `decode_continue/2` | 6.1 |
| llm_tool (7 KiB) | 1-byte chunks | `:json.decode_start/3` + `decode_continue/2` | 50.4 |
| llm_tool (7 KiB) | random 1-16 B chunks | re-decode the buffer after each chunk | 57.9 |
| long_string (332 KiB) | whole document | `Formata.decode/3` | 2.0 |
| long_string (332 KiB) | 4096-byte chunks | `:json.decode_start/3` + `decode_continue/2` | 48.4 |

Interpretation:

* Large and medium chunks (4–64 KiB, 1–256-byte token deltas) of compact
  JSON improved 2.1–3.7×, long strings 2.6–2.9×, 1-byte chunks 2.0×, and
  reductions fell up to 19× (deep nesting).
* Small token deltas (1–16 bytes) improved 1.65–2.0×. The remaining cost is
  a fixed ~0.3–0.4 µs per `feed/2` (one machine call, one struct update,
  position, settling the token); fewer, larger chunks are cheaper.
* Pretty-printed JSON improved less (1.4–1.8×): its cost is mostly
  whitespace, scanned byte by byte, and newlines, which take the per-byte
  path of position tracking.
* A whole document in a single `feed/2` is dominated by garbage collection
  of the event list returned at once (about 40,000 events for the 396 KiB
  document): with a pre-sized heap (`min_heap_size: 2_000_000`) the same run
  takes about 11 ms instead of 22 ms. Feeding chunks keeps the live event
  list small.
* Event paths are forward lists, so each nested container needs its own
  copy of its path: memory for events is O(depth) per event and O(depth²)
  for a document nested `depth` levels deep (the `deep` workload, 400
  levels: 2,001 events holding 652k words). Its time is dominated by heap
  growth for those paths, not by parsing (reductions fell 17–19×, time
  1.3–2.9×). `:max_depth` bounds it.
* The one-shot decoders remain faster when the whole document is available;
  the stream exists for input that arrives incrementally.

#### OTP `:json` as a backend

`:json.decode_start/3` and `:json.decode_continue/2` (OTP 27+) were evaluated
as a replacement and rejected:

* A pending token is re-parsed from its start on every continuation, so a
  long string streamed in small chunks is quadratic: a 256 KB string takes
  1.5 s in 16-byte chunks versus 0.2 ms whole, and the 332 KiB `long_string`
  document takes 48 ms in 4 KiB chunks.
* It emits nothing until a value completes (there is no key callback), so it
  cannot produce the current `:key`/`:start_*` events as input arrives.
* It keeps duplicate keys (`{"a":1,"a":2}` decodes to `%{"a" => 1}`),
  reports errors as exceptions such as `{:invalid_byte, 93}` without a
  position, and supports neither comments nor trailing commas.

It is much faster for complete input, which is what `Formata.decode/3` is
for; a hybrid would add a second parser without serving the streaming case.

### Phoenix JSON library

Phoenix requires `decode!/1`, `encode!/1`, and `encode_to_iodata!/1` of its
`:json_library` (the raising functions of Elixir's `JSON`); Plug's JSON parser
calls `decode!/1`, or `decode!/2` through an MFA tuple. `Formata.JSON`
implements them:

* Decoding shares the strict decoder with the portable codec, so request
  bodies and socket messages get the same defaults: RFC 8259, string keys,
  and duplicate keys rejected. `decode/2` returns structured errors and
  `decode!/2` raises the first `Formata.Error`.
* Encoding delegates to Elixir's `JSON` rather than Formata's strict encoder.
  Phoenix and LiveView pass atom keys and values and application structs;
  the strict portable domain rejects those by design. Structs use the
  standard `JSON.Encoder` protocol, so existing `@derive JSON.Encoder`
  declarations keep working; the internal `Formata.JSON.Backend` fork and its
  protocol stay private.
* Application-only decode options add `floats: &Decimal.new/1` (or another
  one-argument callback) and `objects: :ordered_objects`. The number callback
  receives the original fractional/exponent token, without float conversion;
  integers remain integers and callback exceptions propagate. Decimal stays
  a consumer dependency, with no compile-time optional integration.
* The existing ordered-object implementation is public as
  `Formata.JSON.OrderedObject`, with `Access`, `Enumerable`, and Elixir's
  `JSON.Encoder`. Duplicate detection still walks every object before
  returning either maps or ordered objects. Ordered encoding uses OTP's
  checked key-value-list encoder to reject encoded key collisions.
* `pretty: true` formats Elixir JSON's encoded iodata with the existing JSON
  formatter, preserving its protocol support and ordered pairs. Unknown or
  invalid options raise `Formata.Error` (`:unsupported` / `:invalid_option`).
  The portable codec's value domain and accepted options are unchanged.
* Checked end to end with Phoenix 1.8.16 and Plug 1.20.3 (`Plug.Parsers`,
  `Phoenix.Controller.json/2`, `Phoenix.Socket.V2.JSONSerializer`).

### JSON5

* `Formata.Codec.JSON5` has its own recursive-descent parser. The JSON
  decoder was not extended with JSON5 switches, so JSON5 semantics (quotes,
  identifiers, hexadecimal, `Infinity`/`NaN`) cannot leak into `:json`. No
  regular-expression rewriting into JSON is used; the only regular
  expressions classify a single non-ASCII code point by Unicode general
  category for `IdentifierName`.
* Special values map to `:infinity`, `:negative_infinity`, and `:nan`, the
  atoms already used by TOML and YAML. The encoder accepts them in addition
  to the JSON domain and writes `Infinity`, `-Infinity`, `NaN`.
* Converting to `:json` keeps the JSON encoder's rule: non-finite numbers are
  `:unrepresentable` at their path unless a transform (for example
  `:special_floats_to_strings`) is requested. JSON Schema validation rejects
  them as `:non_json_value`.
* `:json5` takes no decode options; `comments`/`trailing_commas` are
  rejected because JSON5 always allows both.
* Finite literals outside the float range are errors, not `Infinity`;
  underflow to `0.0` follows `:erlang.binary_to_float/1`, as in `:json`.
