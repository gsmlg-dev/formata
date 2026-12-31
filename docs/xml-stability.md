# XML API and resource limits

## Choosing an entry point

| Operation | Prepare once | Run | Successful result |
| --- | --- | --- | --- |
| Read a tree | | `Formata.XML.decode/2` | `{:ok, document}` |
| Write XML | | `Formata.XML.encode/2` or `encode_to_iodata/2` | `{:ok, bytes_or_iodata}` |
| Query a tree | `Formata.XML.XPath.compile/2` for expressions and `Formata.XML.XPath.prepare/2` for trees | `Formata.XML.xpath/3` | `{:ok, scalar_or_nodes}` |
| Query chunks | `Formata.XML.Stream.compile_xpath/2` | `Formata.XML.Stream.xpath/3` | Enumerable of `{:ok, node}` |
| Transform | `Formata.XML.XSLT.compile/2` | `Formata.XML.transform/3` | `{:ok, bytes}` in the selected encoding (default UTF-8) |
| Transform into a tree | Same stylesheet | `Formata.XML.XSLT.transform_to_document/3` | `{:ok, document}` |
| Canonicalize | Optional XPath selector | `Formata.XML.canonicalize/2` | `{:ok, utf8_bytes}` |
| Validate | `Formata.Schema.xml_schema/2` or `Formata.Schema.XMLInference.compile/2` | `Formata.validate/3` | `:ok` |
| Infer an XSD | | `Formata.Schema.infer_xml_schema/2` or `Formata.Schema.XMLInference.generate/2` | `{:ok, document_or_bytes}` |

Compiled queries, stylesheets and schemas can be shared by concurrent callers.
An optional prepared XPath context shares the tree index across evaluations.
Each run owns its variables and resource counters. Keep source text or the
document to recompile or rebuild a context after an upgrade. Compiled internal
representations and generated names are implementation details. Compile
namespace bindings and module resolution into a plan before reusing it.

A failure returns `{:error, [error | rest]}`. Match `Formata.Error.kind`
and `code` for control flow. Use `location`, `path`, `schema_path` and
`details` when present for diagnostics. Message wording and operation counts
can change between releases. A stream delivers an error as its last item.
Stopping early skips validation of the unread input. Never discard error
items while collecting results that must come from a complete document.

## Limits and migration from 0.18

Use unique keyword options. Duplicate XML and token limits now produce
`:invalid_option`. Merge defaults and overrides with `Keyword.merge/2`
before calling Formata. Resolver callbacks are application code. XSLT
reports resolver exceptions, throws and explicit callback exits as
`:resolution_failed`, retaining only the exception type, `:throw` or `:exit`.
An explicit `{:error, reason}` preserves the supplied reason. Neither XSLT
nor XSD loads referenced resources implicitly. Stylesheet imports and includes
use `:resolver` at compile time. Supply `:document_resolver` separately on
each transformation to allow runtime data lookups.

| Area | Default budget | Unit or scope |
| --- | --- | --- |
| Tree codec | `max_bytes: 16_777_216`, `max_nodes: 100_000` | Input or serialized output per call |
| Elements | `max_depth: 128`, `max_attributes: 256` | Root at zero, attributes include namespace declarations |
| XPath | `max_nodes: 250_000`, `max_operations: 2_000_000` | Indexed occurrences and work per evaluation |
| Streaming XPath | `max_token_bytes: 16_777_216`, `max_match_nodes: 100_000`, `max_match_bytes: 16_777_216` | One raw token or captured outer subtree |
| XSLT | `max_documents: 64`, `max_index_nodes: 250_000`, `max_template_depth: 256` | Module graph, indexed occurrences across all documents, nested dispatch |
| XSLT runtime documents | `max_external_documents: 64`, `max_external_bytes: 16_777_216` | Distinct documents retrieved through the runtime callback and their combined XML bytes |
| XSLT key tables | `max_key_entries: 250_000`, `max_key_bytes: 16_777_216` | Unique associations and distinct value payload across all keys |
| XSLT execution | `max_operations: 2_000_000`, `max_output_bytes: 16_777_216` | Shared XPath and instruction budget, final output bytes |
| XSD | `max_documents: 64`, `max_components: 100_000`, `max_operations: 2_000_000` | Composition, schema components, instance validation |
| Inference | `max_samples: 256`, `max_fields: 10_000` | Aggregate sample count and generated declarations |

Within each document, XSLT charges each distinct key name and string value
once for the string's UTF-8 bytes, and one entry per associated source occurrence. Two nodes with
the same key and value take two entries and share one payload. Separate
key names count separately. Repeated declarations for the same association
still consume computation but do not double charge storage. Optional
namespace nodes are indexed only for stylesheets using a namespace axis
or copy operation. QName matching always uses resolved names.

Budgets bound specific dimensions of work. They do not cap VM memory,
elapsed time, consumer retention or work done by a resolver. Use a trusted
catalog, stream large sources in chunks and process results incrementally.
See [streaming XPath](xml-streaming.md), [XSLT](xslt.md), [XSD conformance](xsd-conformance.md)
and [inference](xml-inference.md) for details.

## Reproducing measurements

From a source checkout with dependencies installed, run the following.

```sh
export MIX_ENV=test
mix run --no-start bench/xml.exs --records 10,100,1000 --iterations 21
mix run --no-start bench/xml_namespaces.exs
mix run --no-start bench/xml_stream.exs
mix run --no-start scripts/fuzz_xml.exs --seed 1900 --cases 1000
mix run --no-start scripts/fuzz_xml_stream.exs --seed 1719 --cases 1000
```

The general benchmark checks each result and prints tab-separated median
and p95 latency and BEAM reductions after three warmups. Each workload runs
in its own process. Raw and compiled variants use the same decoded source.
Streaming includes chunk parsing and collecting results. Inference includes
compilation and validation. Compare runs on the same VM, scheduler count
and hardware. These measurements do not set release thresholds.

The namespace benchmark counts 3,000 children inheriting 20 bindings with
a precompiled stylesheet over an existing tree. Run the same script against
both releases to isolate the index change. The separate streaming benchmark
samples process memory and referenced binaries while counting attributes.

The first fuzz runner generates mixed XML content, checks serialization and
canonicalization, compares XPath entry points, runs keyed transformations,
infers XSD and validates the samples. It also mutates XML, XPath, XSLT and
XSD inputs. A shorter fixed-seed run is part of ExUnit. The streaming runner
compares matches and terminal errors against the tree APIs across random chunk
boundaries. Preserve the failing seed and case count to reproduce a failure.
Neither runner requires network access or external XML processors.
