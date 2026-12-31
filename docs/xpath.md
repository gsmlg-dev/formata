# XPath 1.0 queries

Formata supports the 13 axes and 27 core functions of
[XPath 1.0](https://www.w3.org/TR/1999/REC-xpath-19991116/). Use
`Formata.XML.xpath/3` with a decoded document, a standalone element or a
prepared context. The return value is `{:ok, result}` or `{:error, errors}`.

## Choose what to reuse

| Workload | Reuse |
| --- | --- |
| One expression on one tree | Pass the tree and expression directly |
| One expression on many trees | Compile the expression with `Formata.XML.XPath.compile/2` |
| Several expressions on the same tree | Build an index with `Formata.XML.XPath.prepare/2` |
| Repeated expressions and one tree | Pass a prepared context and compiled expressions together |
| A large input arriving in chunks | Use the supported [streaming XPath](xml-streaming.md) subset |

```elixir
alias Formata.XML
alias Formata.XML.XPath

{:ok, doc} = XML.decode(~s(<r xmlns="urn:stock"><i sku="A">2</i><i sku="B">3</i></r>))
{:ok, ctx} = XPath.prepare(doc, id_attributes: ["sku"])
{:ok, items} = XPath.compile("/s:r/s:i", namespaces: %{"s" => "urn:stock"})

XML.xpath(ctx, "sum($items)", variables: %{"items" => items})
# {:ok, 5.0}
XML.xpath(ctx, "id($sku)/text()", variables: %{"sku" => "B"})
# {:ok, ["3"]}
```

The context retains the tree, occurrence index and ID table. Variables,
query results and remaining operation counts are local to an evaluation.
Rebuild the context when the tree changes. For a single query, direct
evaluation avoids building namespace nodes unless a query needs them.
Recompile queries and rebuild contexts after a package upgrade.

### Namespaces and identity

A document starts at its document node. A standalone element starts at the
element with a synthetic document parent. Absolute paths start at the
document node in both cases. For a detached subtree, Formata recovers the
bindings used by the root's expanded name and its own prefixed attributes.
Ancestor declarations unused by those names cannot be recovered reliably.
Query the original document to preserve all inherited bindings and language
attributes.

Unprefixed name tests match names in no namespace. Give a default namespace
an explicit prefix in `:namespaces`. Expression prefixes are independent of
the prefixes in the input. The `namespace` axis enumerates in-scope bindings
by prefix, starting with the default binding when present. Namespace nodes
belong to their element. Two elements that inherit the same binding have
distinct namespace nodes.

Node-set results preserve document order and deduplicate by occurrence.
Equal-valued siblings remain distinct. Adjacent text and CDATA form one
XPath text node. The original AST remains unchanged.

- `//i[1]` selects the first matching child of each parent.
- `(//i)[1]` selects the first matching node in document order.
- `preceding::i[1]` selects the nearest preceding match.
- `(preceding::i)[1]` selects the earliest preceding match in document order.

Comparisons between two node-sets are existential. Both `A = B` and
`A != B` can hold when different pairs supply the matching and differing
values. For a boolean operand, the node-set converts to its existence value.

### Document IDs

`id()` recognizes `xml:id` on every tree. To use DTD types, pass
`dtd: :internal` when decoding XML and keep the complete document.
Both direct evaluation and `XPath.prepare/2` read the document's internal
`ATTLIST` declarations. The first declaration for a given element and
attribute pair determines whether that attribute is an ID. Both names
match by prefix and local name as written in the XML, even when another
prefix has the same namespace URI.

A detached element has no DTD. Use `:id_attributes` to register additional
ID attributes by expanded name, either during preparation or for a direct
query. Within one document the first element with a given ID wins. Each
document loaded by XSLT has its own ID table. The index ignores invalid
identifiers and leaves DTD validity checks to the application.

### Numbers and limits

Numbers use binary64 with `:nan`, `:infinity` and `:negative_infinity` for
non-finite values. Integer variables and the corresponding decimal literals
use the same rounding rule. Bind identifiers as strings when exact decimal
digits matter. XPath 1.0 numeric literals exclude exponents and integer
string conversion produces plain decimal digits.

Preparation accepts `:id_attributes`, `:namespace_nodes` and the runtime
limits below. Only preparation sets the ID attribute names for a context.
Indexing an internal subset consumes the current operation budget for each
declaration. Prepared evaluations reuse that index.

| Limit | Default | Prepared behavior |
| --- | ---: | --- |
| `max_nodes` | 250,000 | Counts all indexed occurrences, including namespace nodes when enabled |
| `max_operations` | 2,000,000 | Preparation and each subsequent evaluation get separate budgets |
| `max_string_bytes` | 16,777,216 | Bounds coalesced input text and evaluated strings |

A query can tighten these limits. Larger values are capped at the preparation
limits. A compiled variable selector runs once per evaluation and shares the
same index and query budget. Expression limits `:max_depth` and `:max_bytes`
apply at compile time.

Preparation includes namespace nodes by default. For trees with many
inherited bindings, `namespace_nodes: false` reduces memory use while keeping
prefixed element and attribute tests available. A query or compiled variable
selector using the namespace axis then returns `:namespace_axis_unavailable`.

## Reproducing the checks

Run `mix test test/formata/xml/xpath_test.exs test/formata/xml/xpath test/formata/xml/dtd_id_test.exs`.
Set `FORMATA_XPATH_REFERENCE_PYTHON` to a Python interpreter with lxml
installed to include the independent differential tests.

Download the [libxml2 2.14.6 ZIP](https://codeload.github.com/GNOME/libxml2/zip/refs/tags/v2.14.6)
and run `mix run --no-start scripts/check_xpath_conformance.exs /path/to/libxml2.zip`.
The offline runner verifies the archive SHA-256, pairs expressions with
the bundled result dumps and checks both direct and prepared evaluation.
It covers all 327 entries in the XPath expression and document suites.
XPointer is outside this comparison.

- 315 results agree with the reference, including one syntax rejection.
- 10 exponent literals accepted by libxml2 must produce syntax errors.
- 2 large integer strings must use the exact decimal form of the binary64
  value where the reference emits scientific notation.

The runner compares the node descriptions recorded by libxml2, which
include node kinds, names, text and selected element attributes. It maps
CDATA to XPath text, follows the dump's whitespace and UTF-8 display
conventions, and normalizes the order of namespace-only results. For
the five ID cases, the runner also compares the unmodified XML document
decoded with `dtd: :internal` against a detached root with an explicit
`:id_attributes` option. Both direct and prepared evaluations must agree.
Each case counts once. This regression catalog covers a subset of XPath 1.0.

Run `MIX_ENV=test mix run --no-start bench/xpath.exs` to compare repeated
queries on 1,000 records. The benchmark reports the median wall time and
BEAM reductions over nine samples after two warmups. Compilation and XML
decoding are outside the measurement. Prepared queries exclude the one-time
index build, which is measured separately.
