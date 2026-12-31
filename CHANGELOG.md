# Changelog

All notable changes to this project are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the project uses
[Semantic Versioning](https://semver.org/).

## [Unreleased]

## [0.25.0] - 2026-12-31

### Internal XML document types

- Add opt-in `dtd: :internal` for XML parsing. The default remains `:forbid`. External subsets, external entities and parameter entities stay disabled.
- Parse a standalone DOCTYPE with `Formata.XML.DTD.parse/2`, inspect `Document.doctype` or consume a `{:doctype, ast}` stream event. Preserve element content models, attribute definitions and general entity declarations.
- Expand balanced internal content, normalize tokenized attributes and apply defaults before namespace resolution. Bound DTD size, declaration count, model nesting, entity depth, expansion count and replacement bytes.
- Use declared ID types for XPath and XSLT `id()`. Normal XML serialization, canonicalization and data mapping omit DOCTYPE and retain expanded content. DTD validity checks are outside this release.
- Match 1,156 of 1,157 scoped W3C cases. One XML 1.7 declaration remains unsupported. With internal DTDs enabled, the default and Xalan compatibility profiles each gain 21 matches, reaching 1,589 and 1,664 of 1,690 respectively.

## [0.24.0] - 2026-12-31

### XML input encodings

- Decode UTF-16 with a BOM, declared UTF-16LE and UTF-16BE without a BOM, ISO-8859-1 and US-ASCII alongside UTF-8. Reject conflicting declarations, invalid units and truncated characters.
- Share incremental decoding across tree and stream parsing, XPath, canonicalization, XSD, inference, XSLT and XML resolvers. Decoded strings and explicit encoding fields use UTF-8.
- Keep input limits and error offsets in original bytes including the BOM. Streaming token limits count decoded UTF-8 bytes excluding the BOM.
- Exercise 312 W3C XML cases whole and byte by byte. Run Xalan against original input bytes. Both profiles add a UTF-16 match. Four more default results pass the same-encoding XML tree comparison, bringing default matches to 1,568 and Xalan compatibility with raw output enabled to 1,643 of 1,690.

## [0.23.0] - 2026-12-31

### XSLT 1.0 output and Xalan compatibility

- Add UTF-16, ISO-8859-1 and US-ASCII output alongside UTF-8. Honor the serialized byte limit after transcoding and emit numeric references where the output method permits them.
- Add optional `compatibility: :xalan` for HTML layout and entities, XML fragments, computed names, attribute sets, copy operations and comment and processing instruction recovery. The default remains `:strict`.
- Support selected collation rules including Polish and Russian letter order, Greek alphabetic numbering and overlapping count boundaries in the Xalan profile.
- Keep `disable-output-escaping` off by default in both profiles. Trusted transformations can enable it separately with `allow_disable_output_escaping: true`. The document API always returns ordinary text.
- Compare both profiles against the same 1,690 pinned Xalan cases, including the supplied sort parameters. Default options match 1,563. Xalan compatibility with raw output allowed matches 1,642. Both retain every previous match. Keep 35 negative checks separate.

## [0.22.0] - 2026-12-31

### XSLT 1.0 multi-document transformations

- Add `document()` for scalar and node-set references, explicit base nodes, original stylesheet modules and simple `xml:id` fragments. Resolve relative references against their declaring module or source node, including nested `xml:base`.
- Supply `:document_resolver` and `:source_uri` per transformation. Compile-time `:resolver` remains separate. No files or network resources are opened implicitly. Explicit resolver exits now return a structured `:resolution_failed` error.
- Reuse each resolved tree within a transformation. Preserve identity and document order across unions. Scope absolute paths, `id()`, `key()`, template dispatch and numbering to the current document. Build keys on first lookup in each tree.
- Limit retrieved data with `:max_external_documents` and `:max_external_bytes`. Share the node index, operation and key budgets across all documents.
- Match 1,560 of 1,690 pinned Xalan outputs, up from 1,524 with no lost matches. Check five document-related errors in addition to the 30 decimal-format errors.

## [0.21.0] - 2026-12-31

### XPath 1.0

- Reuse a document index and ID table across queries with `Formata.XML.XPath.prepare/2`. Each evaluation has independent variables and resource counters. Set `namespace_nodes: false` to omit namespace nodes when the namespace axis is unused.
- Reduce repeated traversal for descendant and sibling queries, first-position predicates and unions while preserving document order and node identity.
- Round large integer variables consistently with decimal literals. Recover namespace bindings used by a detached root and its prefixed attributes, and improve syntax error positions for malformed qualified names.
- Add a reproducible benchmark and an offline check of 327 libxml2 XPath cases in both direct and prepared modes. Track 315 matches and assert the expected behavior for 10 exponent literals and 2 large integer strings.

## [0.20.0] - 2026-12-31

### XSLT 1.0 compatibility

- Add decimal formats, `format-number()`, processor properties, availability checks and zero-argument `generate-id()`. Handle small and non-finite `xsl:number` values using their XPath string value.
- Compile literal stylesheets, namespace aliases, guarded extension calls and fallback branches. Receive optional `xsl:message` events with `:on_message` and stop on terminating messages.
- Support dynamic sort options, case ordering and standalone namespace node copies. Coalesce stylesheet text across comments and processing instructions before stripping whitespace.
- Serialize CDATA, external XML document type identifiers and explicit XML or HTML indentation. DTD parsing, external document loading and extension execution remain disabled.
- Match 1,524 of 1,690 pinned Xalan outputs, up from 1,365 with no previously matching cases lost. Track 166 remaining gaps and check 30 invalid number format cases separately.

## [0.19.0] - 2026-12-31

### Performance and stability

- Avoid building per-element namespace nodes for XSLT programs that neither copy nodes nor select the namespace axis.
- Limit XSLT key indexes to 250,000 distinct associations and 16 MiB of distinct string values by default. Configure `max_key_entries` and `max_key_bytes` per transformation.
- Reject duplicate XML resource options and convert stylesheet resolver exceptions and throws to structured `resolution_failed` errors.
- Add reproducible latency, reductions and memory benchmarks, deterministic XML-family mutation tests, streaming differential fuzzing and an XML API migration guide.

## [0.18.0] - 2026-12-31

### Added

- Infer an editable XML Schema 1.0 document from one or more XML trees or binaries with `Formata.Schema.infer_xml_schema/2`.
- Generate UTF-8 XSD or compile a validator with `Formata.Schema.XMLInference`. Inference checks every sample and bounds input size, declaration count and output bytes.
- Handle optional and repeated children, sibling order, attributes, mixed content, nils and scalar types. Review the broader choice model used for conflicting repetitions. Foreign application namespaces and `xsi:type` remain unsupported.

## [0.17.0] - 2026-12-31

### Added

- Compile and execute streaming XPath over binary chunks. Select forward paths, unions, attributes, positional predicates, text and subtrees in document order. Unsupported queries fail before opening the producer.
- Add shallow matches and token, match and operation limits. Completed siblings can be released during enumeration.
- Include a reproducible benchmark for 10,000 to one million records and document the memory cost of selecting whole subtrees.

## [0.16.0] - 2026-12-31

### Fixed

- Check URI references, inherited exact-length bounds, unions containing `xs:anySimpleType`, prohibited attributes and group determinism in XSD 1.0.
- Provide an opt-in XML namespace schema for offline imports.

### Conformance

- Check a pinned revision of the W3C suite alongside the two historical profiles. The revised selection matches 38,883 of 38,900 verdicts with zero unexpected acceptances, three unexpected rejections, 13 unassessed and one blocked.
- Preserve the historical baselines and document the changed verdicts. Historical standard and legacy runs retain nine and seven unexpected acceptances respectively.

## [0.15.0] - 2026-12-31

### Added

- Serialize UTF-8 HTML and text with `xsl:output`, including automatic HTML selection, void elements, boolean attributes and charset metadata. The document API retains its single-root contract.
- Add transformation-local `generate-id()` and 497 additional libxslt comparisons.
- Check 1,690 Apache Xalan fixtures offline. Track 325 remaining gaps by case and reason, including unsupported features and DTDs.

## [0.14.0] - 2026-12-31

### Added

- XSLT imports, includes and `xsl:apply-imports` with an explicit compile-time
  resolver, precedence ordering, cycle detection and document limits.
- Per-source `xsl:key` indexes, `key()`, `current()`, attribute sets and
  single, multiple and document-wide numbering.

## [0.13.0] - 2026-12-30

### Added

- Native XSLT 1.0 subset with reusable stylesheets, template matching,
  modes, named calls, variables, parameters, conditions and sorted iteration.
- XML output via `Formata.XML.transform/3` and validated document trees via
  `Formata.XML.XSLT.transform_to_document/3`. Both support literal and
  computed names, attribute templates, copying and namespace handling.
- Shared resource limits for XPath and template execution. External document
  loading, imports, includes and extension functions remain disabled.

## [0.12.0] - 2026-12-30

### Added

- An expanded offline W3C XSD 1.0 regression suite with 38,326 checks
  and separate baselines for the default and legacy profiles.
- Opt-in historical pattern syntax, Unicode 3.2 categories and gMonth
  syntax. ENTITY and ENTITIES validation uses caller-supplied names.
- Explicit support for supplementary schema locations, unavailable resolver
  resources and validating an undeclared root via its `xsi:type`.

### Fixed

- Recursive anonymous complex types at element boundaries, simple content
  inheritance, attribute wildcards and fixed facets across restrictions.
- Comparisons of timezone-qualified `xs:time` values across midnight.

## [0.11.0] - 2026-12-30

### Added

- XPath namespace nodes with per-element identity, scope and prefix shadowing.
- XPath `id()` lookup for `xml:id` and explicit `:id_attributes`, completing
  the 13 axes and 27 core functions for Formata's DTD-free XML model.
- Runtime XPath variables, including expanded names and compiled selectors
  for node-sets, with a shared per-evaluation resource budget.

## [0.10.0] - 2026-12-30

### Added

- Transitive XSD substitution groups with abstract heads, type derivation,
  `block` and `final` checks, and ambiguity detection.
- `xs:redefine` for simple and complex types, model groups and attribute
  groups via the existing compile-time resolver.
- Namespace-aware `xs:QName` and enumerated `xs:NOTATION` values, including
  comparisons in identity constraints.
- Unicode block escapes in XSD patterns, including `\p{IsGreek}` and
  `\P{IsBasicLatin}`, with no runtime dependency.
- Expanded offline regression checks to 7,134 selected W3C XSD 1.0 cases.

## [0.9.0] - 2026-12-30

### Added

- Multi-document XSD compilation with an explicit resolver for includes
  and imports, namespace checks and shared document and byte limits.
- Named groups, attribute groups, element and attribute wildcards, type
  restrictions, abstract declarations and derivation checks for `xsi:type`.
- Typed `xs:key`, `xs:unique` and `xs:keyref` validation, plus document-wide
  ID, IDREF and IDREFS checks.
- Optional offline regression checks for 2,562 selected W3C XSD 1.0 cases
  with a reviewed baseline of known gaps.

## [0.8.0] - 2026-12-29

### Added

- Native validation of a self-contained XML Schema 1.0 subset through
  `Formata.Schema.xml_schema/2`, `Formata.Schema.check/3`, and
  `Formata.validate/3`. Schemas and instances can be UTF-8 XML, decoded
  documents, or standalone elements.
- Namespace-aware declarations, simple type restrictions, lists, unions,
  and complex content models with occurrence bounds. Compilation and
  validation have separate work limits and perform no external I/O.

## [0.7.0] - 2026-12-29

### Added

- Native inclusive and exclusive Canonical XML 1.0 for UTF-8 XML documents
  and standalone elements, with optional comments, inclusive prefix lists,
  and binary or iodata output.
- XPath selection of a single subtree with its original namespace context
  and mode-specific handling of inherited `xml:*` attributes.

## [0.6.0] - 2026-12-29

### Added

- Native XPath 1.0 queries on Formata XML documents and elements, with
  reusable compiled expressions, namespace bindings, predicates, union,
  arithmetic, comparisons and scalar functions. The supported subset excludes
  the namespace axis, `id()`, variables and extension functions.
- Per-call limits on expression bytes, nesting, indexed nodes, evaluation
  work and string size. The XML tree and runtime dependencies are unchanged.

## [0.5.0] - 2026-12-29

### Added

- Native Elixir `:xml` codec for UTF-8 XML 1.0 with an ordered document tree,
  namespace-aware queries, mixed content, and validated binary or iodata
  output. There are no new runtime dependencies.
- Incremental XML events and explicit, reversible JSON-compatible mappings.
  The codec bounds bytes, nodes, depth, and attributes per element and
  rejects DOCTYPE declarations and user-defined entities.

## [0.4.1] - 2026-11-27

### Fixed

- Include the existing `:union_keyword` option in the native JSON Schema
  encoder's type contract. Downstream Dialyzer analysis on OTP 28 can now
  retain successful native exports instead of inferring an error-only
  return (#4). Public APIs, wire schemas, and structured errors are unchanged.

### Added

- Strict consumer Dialyzer regression checks using the original issue probe,
  native compilation, and map/list projection, with Formata in the dependency
  PLT and no warning exceptions. CI and Release run the check alongside
  runtime regressions for successful exports and invalid definitions.

## [0.4.0] - 2026-11-25

### Added

- `Formata.ImageInfo` reads image formats, MIME types, variants, and dimensions
  from binaries using a namespaced fork of `ex_image_info` 1.0.0.

## [0.3.5] - 2026-11-18

### Added

- Public JSON Schema document checking and strict registration preflight via
  `Formata.Schema.JSONSchema.check_document/2` and `preflight/2` (#3).
  Audits include unused branches, scoped IDs/anchors, recursive pointers,
  explicit external registries/loaders and configurable resource limits.
  Loaded resources are captured for subsequent offline validation.
- Public native schema wire export and conservative Draft 7 import through
  `Formata.Schema.Native.to_json_schema/2` and `from_json_schema/2` (#2).
  Export supports metadata exclusion and explicit custom-validator omission;
  native unions use `anyOf`. Import rejects unsupported constraints and
  exclusive `oneOf`, with structured errors and string-only property keys.

### Fixed

- JSON Schema compilation checks built-in meta-schema keyword shapes,
  returning structured schema errors for malformed constraints before
  instance validation can raise.

## [0.3.4] - 2026-11-18

### Added

- Application JSON APIs for internal request #1: `Formata.JSON.decode/2`
  returns structured errors and accepts exact float-token callbacks (such as
  `floats: &Decimal.new/1`) and `objects: :ordered_objects`. Both decode
  variants preserve strict duplicate-key rejection; the portable codecs
  retain their existing value domain and options.
- Public `Formata.JSON.OrderedObject` with `Access`, `Enumerable`, and
  `JSON.Encoder` support for order-preserving configuration edits. Encoding
  rejects duplicate encoded keys.
- `pretty: true` on `Formata.JSON.encode!/2` and `encode_to_iodata!/2`,
  including atom keys/values, standard temporal values, derived structs,
  and nested ordered objects.

### Changed

- Remove the imported backend namespaces without compatibility aliases.
  Native schema definitions now use `Formata.NativeSchema` (including its
  `Error` and `Walker` modules); `Formata.Schema.Native` remains the adapter
  for compilation, pure validation, and casting. Recompile existing schemas
  to replace backend module references in compiled structs.
- Rename internal backends to `Formata.JSON.Backend`, `Formata.TOML`,
  `Formata.YAML.Reader`, `Formata.YAML.Writer`, `Formata.JSONSchema`, and
  `Formata.JSONPointer`. Erlang YAML modules, records, and headers use
  `formata_yaml` names. Error metadata reflects the new backend modules;
  serialized YAML tag URIs and upstream license attribution are preserved.
- Align test files, helper modules, and fixture directories with the current
  backend namespaces. Ported suites now live alongside the corresponding
  module tests, without a separate vendor test namespace.

## [0.3.3] - 2026-11-14

### Fixed

- Replace three deprecated Erlang catch expressions in the YAML binary
  constructor and constructor-module probe. Invalid Base64 still returns
  `not_a_binary` with its token and location, including missing padding;
  module probing still attempts loading before checking exports.

### Added

- Clean Erlang compilation gates in CI and Release with warnings treated
  as errors and `warn_deprecated_catch` explicitly enabled on OTP 28.
- Regression coverage for Base64 constructor modes and constructor-module
  probing, including available but unloaded modules.

## [0.3.2] - 2026-11-14

### Fixed

- YAML 1.2 implicit incomplete integers (`+`, `0x`, `0o`) remain strings;
  invalid explicitly tagged integers return syntax errors. Explicit YAML
  1.1 documents retain their separate resolution rules.
- YAML decoding validates mapping keys and values before map construction.
  Null scalar keys work, duplicate normalized keys are rejected, and complex
  sequence/mapping keys return an explicit unsupported-key error instead of
  losing entries or exposing parser records. Encoder key types are unchanged.
- Quoted `"<<"` and explicitly tagged `!!str <<` remain literal string keys;
  only the plain implicit merge convention remains unsupported.
- YAML encoding preserves root `nil`, numeric-looking strings such as `.5`,
  leading-space multiline strings, CRLF, controls and U+FEFF. Unsafe block
  values use complete YAML double-quoted escaping. The round-trip guard stays
  enabled, and the previously skipped leading-space emitter test is enabled.
- Anchors before flow collections attach to the collection rather than a
  child or subsequent mapping key.
- Malformed escapes, raw control characters in flow scalars, and unfinished
  flow collections return structured syntax errors with source locations.

### Added

- Per-call YAML `max_depth` (default 128) and `max_nodes` (default 100,000)
  limits, including mapping keys and repeated alias expansions. Decoding
  uses one detailed parse and bounded validation/conversion. Encoding checks
  its input and round-trip verification with the same limits.
- Scoped fixtures from the tagged official YAML Test Suite and independent
  YAML 1.2 typed-node emission checks using test-only `ruamel.yaml==0.18.16`.
  See [the YAML review](docs/yaml-correctness-review.md) for compatibility
  decisions, resource accounting and validation evidence.

## [0.3.1] - 2026-11-13

### Fixed

- TOML assignments reject comments before a value, including inside inline
  tables, while retaining comments in arrays and valid multiline values.
  Missing values at CRLF boundaries now return syntax errors with locations
  instead of an internal error-formatting failure.
- TOML numeric underscores require digits on both sides, including after
  exponent signs; incomplete fractions and exponents return syntax errors.
- TOML date-time separators accept only `T`, `t`, or one ASCII space;
  standalone dates still allow trailing whitespace.
- Encoding rejects invalid UTF-8 map keys with structured `:invalid_key`
  errors before rendering, including nested and inline TOML tables. The
  shared check also protects JSON, JSON5, and YAML encoders.

### Added

- Deterministic TOML grammar-boundary regressions and independent `tomllib`
  decoder comparisons, retaining all 208 valid and 509 invalid pinned
  conformance inputs. See [the correctness review](docs/toml-correctness-review.md).

## [0.3.0] - 2026-11-13

### Added

- `Formata.JSON`, a Phoenix/Plug JSON library module
  (`config :phoenix, :json_library, Formata.JSON`) with `decode!/1,2`,
  `encode!/1`, and `encode_to_iodata!/1`. Decoding is Formata's strict JSON
  decoder (duplicate keys rejected, raising `Formata.Error`); encoding
  delegates to Elixir's `JSON` (`JSON.Encoder` for structs).

## [0.2.1] - 2026-11-13

### Changed

- `Formata.Codec.JSON.Stream` is faster, with the same API, events, and
  errors. Measured on Elixir 1.20 / OTP 28 (method and full results in
  `docs/design.md`): 2.0–3.7× on compact documents fed in 1-byte, 1–256-byte,
  4 KiB, or 64 KiB chunks and on long strings; 1.65–2.0× on 1–16-byte token
  deltas; 1.4–1.8× on pretty-printed documents; 1.7× for a whole document in
  a single chunk; 1.7–6× less allocation. Position tracking no longer
  re-scans every chunk with a per-byte loop; the scanner reuses binary match
  contexts, keeps per-token state in a small record, caches container paths,
  and scans unescaped ASCII eight bytes at a time.
- `bench/json_stream.exs` covers token deltas, network chunks, long and
  escaped strings, deep nesting, pretty-printed documents, `string_deltas`,
  `decode_stream/2`, and OTP's `:json` incremental decoder for comparison.
- Supported versions are documented as Elixir 1.18+ on Erlang/OTP 28+
  (previously OTP 25+), and CI now tests the minimum combination, Elixir 1.18
  on OTP 28, instead of OTP 27.

### Fixed

- `Formata.Codec.JSON.Stream` copied the rest of the chunk for every number
  it finished, making large chunks with many numbers quadratic.

## [0.2.0] - 2026-11-13

### Added

- `:json` decode options `comments: true` (`//` and `/* */` comments where
  whitespace is allowed) and `trailing_commas: true` (one comma after the
  last element of an array or object). They are independent and default to
  `false`; `:json` stays strict RFC 8259 and encoding always produces strict
  JSON. There is no separate JSONC codec.
- `Formata.Codec.JSON.Stream`: an incremental, purely functional parser for a
  single JSON document received in arbitrary byte chunks (for example LLM
  output), with `new/1`, `feed/2`, `finish/1`, and the lazy
  `decode_stream/2`. It emits structure, key, and complete scalar events (and
  optional string deltas), checks completeness at `finish/1`, rejects
  duplicate keys, reports positions across chunks, and enforces depth,
  document, and token size limits.
- `:json5` codec (`Formata.Codec.JSON5`) for JSON5 1.0.0, with special
  numbers mapped to `:infinity`, `:negative_infinity`, and `:nan`.
- `bench/json_stream.exs` measures the stream parser by chunk size.

### Changed

- `Formata.decode(input, :json, opts)` now rejects unknown options and
  invalid option values with `:unsupported` / `:invalid_option` errors;
  previously all options were ignored.
- `Formata.Jason` decoder (fork): opt-in `comments` and `trailing_commas`
  options.

## [0.1.0]

### Added

- JSON, TOML (TOML 1.0.0), and single-document YAML codecs with a documented
  portable value domain, duplicate-key rejection, and strict encoding that
  rejects unrepresentable values.
- `Formata.convert/4` with explicit transformations (`Formata.Transform`).
- Native schemas (`Formata.Backplane.Schema`) with pure validation
  (`validate/3`) over a checked non-transforming subset, unknown-field
  allow/reject, and full casting (`cast/3`) with defaults, coercion,
  transforms, and stripping.
- JSON Schema Draft 7 and Draft 2020-12 with dialect selection, local
  references, explicit remote loaders, and configurable format assertion.
- Structured `Formata.Error` values for parse, encode, schema, validation,
  transform, and unsupported-operation failures.
- No runtime dependencies: the backends are maintained forks of `jason`
  1.4.5, `gsmlg_toml` 1.0.0, `yaml_elixir` 2.12.2, `yamerl` 0.10.0, `ymlr`
  5.1.6, `backplane_schema` 1.10.76, `backplane_json_schema` 1.10.76, and
  `ex_json_pointer` 0.9.0, renamed into the `Formata` namespace (see
  `NOTICE.md`), with their upstream test suites ported.
- Conformance suites in the test run: toml-test 1.0.0 (208 valid, 509
  invalid) and the required JSON-Schema-Test-Suite cases for Draft 7 and
  Draft 2020-12.

### Changed in the forked backends (relative to the upstream releases)

- TOML decoder: offset date-times decode to the correct instant
  (gsmlg-dev/gsmlg_umbrella#13); empty array-of-tables elements and their
  subtables are kept (#14); `true`/`false` are valid bare keys (#15); local
  date-times may be followed by `,` (#16). It now passes the full toml-test
  1.0.0 suite, including TOML 1.0 table-redefinition and inline-table rules,
  string escapes and line-ending backslashes, and lowercase `t`/`z` in
  date-times. Invalid UTF-8 and malformed `\U` escapes return parse errors
  instead of crashing the caller; `-nan` decodes to `:nan`.
- JSON Schema: `format` is an annotation by default when `$schema` is absent
  (gsmlg-opt/backplane#170); error paths render integer segments and escape
  `~`/`/` (#172); `multipleOf` is exact and never raises; IDN-dependent
  `hostname`/`email` checks report `:unsupported_format` instead of raising;
  opaque base URIs (`urn:`) resolve references on Elixir 1.18.
- Native schemas: permissive mode no longer duplicates fields under atom keys
  (gsmlg-opt/backplane#171), so `cast(..., unknown: :allow)` works for
  atom-keyed schemas over string-keyed data.
- Optional `Decimal`/`:idna` integrations, application environment, and
  yamerl's application/supervisor are removed.
