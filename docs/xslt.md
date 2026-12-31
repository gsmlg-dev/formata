# XSLT 1.0 transformations

Use `Formata.XML.transform/3` for a single transformation or
`Formata.XML.XSLT.compile/2` to prepare a stylesheet once. Pass the compiled
value or the original stylesheet to `Formata.XML.XSLT.transform/3`. The first
argument is always the source document. Both inputs accept XML bytes,
`Formata.XML.Document` or a standalone `Formata.XML.Element`. A standalone
element must include the namespace declarations needed by its subtree.

For example, this stylesheet filters a namespaced catalog by price, sorts
the results numerically and uses an attribute value template for the SKU.

```xml
<xsl:stylesheet version="1.0"
    xmlns:xsl="http://www.w3.org/1999/XSL/Transform"
    xmlns:c="urn:catalog" exclude-result-prefixes="c">
  <xsl:output method="xml" omit-xml-declaration="yes"/>
  <xsl:param name="minimum" select="0"/>
  <xsl:template match="/">
    <items>
      <xsl:apply-templates select="c:catalog/c:item[@price &gt;= $minimum]">
        <xsl:sort select="@price" data-type="number" order="descending"/>
      </xsl:apply-templates>
    </items>
  </xsl:template>
  <xsl:template match="c:item">
    <item sku="{@sku}"><xsl:value-of select="."/></item>
  </xsl:template>
</xsl:stylesheet>
```

```elixir
alias Formata.XML.XSLT

{:ok, program} = XSLT.compile(stylesheet)
source = ~s(<catalog xmlns="urn:catalog"><item sku="A" price="12">Tea</item></catalog>)
XSLT.transform(source, program, params: %{"minimum" => 10})
# {:ok, "<items><item sku=\"A\">Tea</item></items>"}
```

`Formata.XML.XSLT.transform_to_document/3` returns the result as a validated
XML document for further queries or schema validation. This API and the default XML serializer
require a single document element and allow comments and processing
instructions around it. The XML serializer escapes text and attributes and
emits a UTF-8 XML declaration by default.

## Supported subset

The implementation follows the [XSLT 1.0 recommendation](https://www.w3.org/TR/1999/REC-xslt-19991116/)
for the following operations.

| Area | Behavior |
| --- | --- |
| Stylesheet | `xsl:stylesheet` or `xsl:transform` with `version="1.0"`, or a literal result element with `xsl:version="1.0"` as an implicit root template. Prefixes are resolved at each instruction. |
| Matching | Root, relative and absolute paths, `/`, `//`, child and attribute steps, node tests, wildcards, predicates and pattern unions. Parenthesized expressions and explicit axes other than child and attribute are allowed only in predicates. Each union branch has its own default priority. Explicit priorities override defaults. The last rule wins a tie. |
| Dispatch | `xsl:apply-templates` with optional selection and mode, named `xsl:call-template` and built-in rules. The built-in rules process children in the current mode, emit attribute and text values, and ignore comments and processing instructions. |
| Bindings | Global and local `xsl:variable`, global and template `xsl:param`, and `xsl:with-param`. Select expressions retain their XPath value types. Content bindings expose their string value to XPath and preserve their nodes for direct `xsl:copy-of`. |
| Control flow | `xsl:if`, `xsl:choose`, `xsl:when`, `xsl:otherwise` and `xsl:for-each`. |
| Sorting | Up to 32 leading `xsl:sort` instructions per iteration or template application. Text defaults to Unicode code point order. Numeric keys use XPath conversion. The `order`, `data-type`, `lang` and `case-order` attributes are evaluated once in the caller’s context. A language hint or explicit case order selects Unicode lowercase comparison with a case tie-breaker (`lower-first` by default). Ties preserve document order. |
| Construction | Literal result elements, `xsl:element`, `xsl:attribute`, `xsl:value-of`, `xsl:text`, `xsl:comment`, `xsl:processing-instruction`, `xsl:copy` and `xsl:copy-of`. Attributes must precede children. A computed attribute cannot declare `xmlns`. Use `{{` and `}}` for literal braces in attribute value templates. |
| Namespaces | XPath unprefixed tests match names without a namespace. Use `exclude-result-prefixes` to omit unused stylesheet bindings. Copying elements retains their in-scope bindings. Copy standalone namespace nodes before attributes or children. Conflicting bindings fail. `xsl:namespace-alias` rewrites literal names and bindings, leaving XPath expressions and computed names unchanged. |
| Whitespace | `xsl:strip-space`, `xsl:preserve-space`, `xml:space` and explicit `xsl:text`. CDATA boundaries are merged before whitespace handling. |
| Output | XML 1.0, HTML or text in UTF-8, UTF-16, ISO-8859-1 or US-ASCII. XML honors `omit-xml-declaration`, `standalone`, `cdata-section-elements` and external identifiers. |

Global parameters use unqualified strings or `{uri, local}` pairs as keys.
Supply binary, boolean, floating-point or exactly representable integer
values within ±(2⁵³ − 1). Values are passed as data. A string such as
`"1 + 2"` stays a string.

## Modules, keys and numbering

Supply an explicit resolver to compile a stylesheet with dependencies.
Relative references use the containing module's URI. For example, the
following catalog can satisfy an include with `href="base.xsl"`.

```elixir
catalog = %{"templates/base.xsl" => base_stylesheet}
resolver = fn %{uri: uri} ->
  case Map.fetch(catalog, uri) do
    {:ok, source} -> {:ok, source}
    :error -> {:error, :outside_catalog}
  end
end
Formata.XML.XSLT.compile(sheet, base_uri: "templates/main.xsl", resolver: resolver)
```

Only trusted catalog entries should be returned. The callback receives
`:kind` (`:include` or `:import`), `:base_uri`, `:location` and `:uri`. The compiler
does not retain this callback. A program containing `document()` retains the
original module trees so it can query their content at runtime. The default
64-document limit counts the principal stylesheet and each reference.
The byte budget covers the expanded graph. Cycles are errors.

Includes have their caller's precedence. Each import has lower precedence
than its parent and later imports outrank earlier ones. `xsl:apply-imports`
searches the imported subtree of the current template. Template priority
and reverse declaration order break ties within a precedence level.

- `xsl:key` declarations with the same expanded name contribute to one
  index per document, built on the first key lookup in that document. `key()` accepts scalar or node-set lookups
  and returns unique nodes in document order. `current()` keeps the outer
  evaluation node inside XPath predicates.
- `xsl:attribute-set` supports composition through `use-attribute-sets` on
  other sets, literal elements, `xsl:element` and `xsl:copy`. Explicit
  attributes take precedence over attributes from sets.
- `xsl:number` supports `single`, `multiple` and `any`, `count`, `from`,
  explicit values, decimal grouping, Latin letters and Roman numerals.
  Values below 0.5, NaN and infinities use the XPath string value. With
  `level="any"`, an empty count retains the previous zero result.
  The Xalan profile also supports alphabetic Greek numbering.
- Use `format-number(1234.5, '#,##0.00')` to produce `1,234.50`. The optional
  third argument names an `xsl:decimal-format` in the expression's namespace
  scope. Named and default formats can customize digits, separators, signs,
  NaN and infinity. Decimal patterns support grouping, quoted affixes,
  negative subpatterns, percent and per-mille scaling, with half-even
  rounding. Patterns are limited to 16,384 bytes. Currency signs and
  scientific notation are unsupported.

## Joining XML documents

Use [XSLT 1.0 document()](https://www.w3.org/TR/1999/REC-xslt-19991116#document)
to read a lookup table, then change the context to that tree before calling
`key()`. In this example the order supplies the SKU and the catalog supplies
the product name.

```elixir
alias Formata.XML
alias Formata.XML.XSLT

sheet = """
<xsl:stylesheet xmlns:xsl="http://www.w3.org/1999/XSL/Transform" version="1.0">
  <xsl:output method="text"/>
  <xsl:key name="product" match="item" use="@sku"/>
  <xsl:template match="/">
    <xsl:variable name="sku" select="/order/@sku"/>
    <xsl:for-each select="document('catalog.xml')">
      <xsl:value-of select="key('product', $sku)/@name"/>
    </xsl:for-each>
  </xsl:template>
</xsl:stylesheet>
"""

files = %{"shop/catalog.xml" => ~s(<items><item sku="A" name="Tea"/></items>)}
resolve = fn %{kind: :document, uri: uri} ->
  case Map.fetch(files, uri) do
    {:ok, data} -> {:ok, data}
    :error -> {:error, :outside_catalog}
  end
end

{:ok, program} = XSLT.compile(sheet, base_uri: "shop/main.xsl")
source = ~s(<order sku="A"/>)
{:ok, "Tea"} = XML.transform(source, program, document_resolver: resolve)
```

The resolver receives `%{kind: :document, location: ref, base_uri: base, uri: uri}`.
The location excludes the fragment, and the URI is the resolved catalog key.
Return `{:ok, input}` with XML bytes, a document or a standalone element.
Return `{:error, reason}` for an unavailable entry. A missing resolver or
lookup failure produces `:resolution_failed`. An invalid reply produces
`:invalid_resolver`. DOCTYPE is disabled by default. Pass `dtd: :internal`
to opt into [internal DTDs](xml-dtd.md) for XML bytes on that call,
including inputs returned by resolvers. A compiled stylesheet does not
enable DTDs on later transformations.

Keep runtime lookup permissions separate from the compile-time module
catalog. Treat dynamic URIs as untrusted data and match the resolved URI
against an explicit allowlist. Formata has no built-in URI transport.
It resolves dot segments, escapes spaces and non-ASCII bytes, and permits
relative catalog identifiers. A reference or resolved identifier is limited
to 8,192 bytes. Leading `..` may remain in a relative identifier.

### URI and node identity

- A single string argument uses the stylesheet instruction's base URI.
  `document('')` queries the original declaring module, including top-level
  data, even when the module was included or imported.
- A node-set argument uses each node's string value and base URI. Supply
  `:source_uri` to identify the main input. Relative references inside
  another document use its retrieval URI. Nested `xml:base` values are
  resolved in order.
- An explicit second argument must be a node-set. Its first node supplies
  a shared base. `document('', /)` selects the current document root.
  With an empty second node-set a relative reference returns no nodes
  ([erratum E14](https://www.w3.org/1999/11/REC-xslt-19991116-errata/)).
  Absolute references still work.
- A simple fragment such as `catalog.xml#tea` selects the element with
  `xml:id="tea"`. An unknown ID returns an empty node-set. XPointer
  expressions are unsupported.
- Repeated references to the same resolved URI share one tree, even across
  fragments. Different source and stylesheet trees must have different URIs.
  Within a transformation the source sorts first, followed by additional
  trees in first-load order. Unions remove duplicate occurrences. Paths
  beginning with `/`, `id()`, `key()`, matching and numbering use the
  context node's document. A global variable starts at the primary source.

Each transformation has its own cache. The additional documents returned
by the resolver share `:max_external_documents` (64) and
`:max_external_bytes` (16 MiB). Binary inputs count their original bytes.
ASTs count their encoded size. Reused source and stylesheet trees do not
consume either allowance. All trees share `:max_index_nodes` (250,000)
and the operation and key budgets.

## Compatibility and messages

`system-property()` reports the XSLT version, vendor and vendor URL.
`function-available()` and `element-available()` test the implemented
library. Use a guard before calling a prefixed extension function.
Evaluating an extension call returns `:unsupported_function`. The internal
subset excludes unparsed entities, so `unparsed-entity-uri()` always
returns the empty string.

Use `extension-element-prefixes` to mark extension instructions. If reached,
an unavailable instruction executes its direct `xsl:fallback` children in
order or fails with `:unsupported_feature` when none are present. Foreign
top-level metadata and foreign attributes on instructions are ignored.
A numeric version other than 1.0 enables limited forward compatibility.
Unknown declarations and attributes are ignored, and unknown instructions
use the same fallback mechanism. Expressions still use XPath 1.0.

Supply `on_message: handler` when transforming to receive a map with the
string value in `:message` and a boolean `:terminate`. Messages are omitted
from the result. By default they are discarded. A terminating message is
delivered before the transformation returns a `:terminated` error containing
the text. A handler exception or throw returns `:message_handler_failed`.

## Output methods

XML and HTML output are compact by default. Explicit `indent="yes"` adds
line breaks around structural content without padding. XML respects
`xml:space` and leaves mixed text intact. The `cdata-section-elements`
lists across modules are combined using expanded names. CDATA terminators
are split and carriage returns use character references. An XML
`doctype-system` with optional `doctype-public` writes an external identifier
without reading it. A consumer that processes DTDs may resolve this
identifier. Formata's parser continues to reject such inputs.
These serialization settings leave the in-memory result tree unchanged.

Use `<xsl:output method="text"/>` to concatenate descendant text in document
order without escaping or markup. The result can be empty. Use
`<xsl:output method="html"/>` for HTML void elements, boolean attributes,
UTF-8 URI escaping and charset metadata in the head. HTML preserves
raw script and style content, so
sanitize untrusted data before using it in these contexts. HTML and text
can serialize a sequence of results.

Without an explicit method, an unqualified first element named `html`
(case insensitive) selects HTML if all preceding text is XML whitespace.
Otherwise Formata uses XML. Set the method explicitly for HTML-only options.
`generate-id(nodes)` returns a transformation-local identifier for the
first node in document order or the empty string for an empty node-set.
Omit the argument to identify the current context node.

### Encodings

`xsl:output` accepts `UTF-8` (the default), `UTF-16` (little endian with a
byte-order mark), `ISO-8859-1` and `US-ASCII` (also `ASCII`). Names are
case-insensitive. The XML declaration and HTML charset metadata identify
the selected encoding. Each source, stylesheet or resolved document can
use a different [XML input encoding](xml-stability.md#xml-input-encodings).
The public tree uses UTF-8 strings. The final `:max_output_bytes` includes
the mark and the bytes of character references. Temporary UTF-8 buffers
allow for the difference in size between encodings.

In XML text and attribute values, an unrepresentable character becomes a
decimal reference. CDATA sections close around references and reopen
afterwards. HTML can also use references in regular text and attributes.
Unrepresentable characters in names, comments, raw markup, scripts or
text-method output return `:unrepresentable`.

### Compatibility and escaping

Pass these independent options to `Formata.XML.XSLT.compile/2` or to a
transformation that takes an uncompiled stylesheet. They apply to the
entire stylesheet, including imported and included modules.

| Setting | Default | Effect when enabled |
| --- | --- | --- |
| `compatibility: :xalan` | `:strict` | Select the Xalan behavior described below. |
| `allow_disable_output_escaping: true` | `false` | Permit an explicit `disable-output-escaping="yes"` on `xsl:text` or `xsl:value-of`. |

**Only permit raw output for trusted stylesheets and trusted values.** It
can insert arbitrary markup or produce malformed output. The Xalan profile
alone keeps this permission off. Only the marked runs are written verbatim.
Copying a result tree fragment with `xsl:copy-of` preserves its hints.
Converting the fragment to a string discards them. Attribute, comment and
processing instruction construction, text output and
`transform_to_document/3` always use the characters as text.

The Xalan profile implements selected conventions for compatibility with
existing stylesheets and output comparisons.

- HTML defaults to line breaks around structural elements, named references
  for common HTML 4 characters, and Xalan-style metadata and URI escaping.
  Set `indent="no"` for compact HTML.
- XML serialization accepts fragments, including comment-only results.
  The document API still requires a single root element. Unsupported
  output encodings fall back to UTF-8 with the actual encoding declared.
- Invalid computed element names drop the wrapper and retain its children.
  Invalid or late attributes are discarded. Text-only constructors discard
  nested elements and their descendants. The serializer repairs comment
  hyphens and processing instruction terminators. A shallow document copy
  can apply attribute sets to its enclosing element.
- Unknown XSLT attributes on literal result elements are ignored.
  Stylesheet comments join adjacent character data, while processing
  instructions separate runs for whitespace stripping.
- Text sorting uses decomposed Unicode strings and compares letters,
  common accents and spacing, then case. Polish and Russian have tailored
  letter ordering. This subset does not implement full Unicode collation.
  Alphabetic Greek numbering accepts `α` or `Α`. Single-level numbering
  includes a boundary matching both `count` and `from`.

## Scope and limits

Unsupported features include extension execution and general XPointer
fragments. There is no implicit file access, network resolution, external
DTD processing or dynamic code execution.

Direct references determine global evaluation order. Templates called while
evaluating a global binding can request another global on demand. Each
binding is evaluated once per transformation. Cyclic dependencies fail.
A variable with template content holds a result tree fragment. Its root
makes it true in a boolean context, even when its text is empty. String
and number conversion use the fragment's text. Use `xsl:copy-of` to insert
its nodes. XPath navigation inside a fragment is unsupported.

The XML limits apply separately to each input. For compiled stylesheets
the compiler already checked the stylesheet. Result construction counts
temporary and final nodes. The byte budget applies separately to temporary
and final content, and the final serialized size is checked again even
when returning the tree. The `:max_string_bytes` limit applies to a whole
result text node, including adjacent values emitted by distinct instructions.
Each XPath expression and each interpolated attribute is limited to 16,384
bytes. XPath nesting is limited to 64.
Template dispatch and all XPath evaluations share the operation budget.
Key indexes share `:max_key_entries` (250,000 distinct associations)
and `:max_key_bytes` (16 MiB of distinct value payload per transformation).
See [XML resource limits](xml-stability.md) for counting rules and
`Formata.XML.XSLT` for runtime options and defaults.

Compilation and evaluation return `{:error, [error]}` on the first problem.
Malformed XML retains the XML parser diagnostic. Invalid result trees may
also produce XML encoder errors.

## Regression tests

Run `mix test test/formata/xml/xslt_test.exs test/formata/xml/xslt` for
the XSLT tests. With `lxml` available in the Python environment specified
by `FORMATA_XPATH_REFERENCE_PYTHON` or on the default `python3` path, the
tests also compare 1,442 transformations against libxslt, including module
resolution, keys, numbering, attribute sets and serialization.

The secondary sort key `position()` has a dedicated regression test.
Formata evaluates every key in the original, unsorted context. This
agrees with JDK 21 for the tested inputs. Results for this case can
differ from libxslt.

### Apache Xalan comparison

Download the [pinned Apache Xalan tests](https://codeload.github.com/apache/xalan-test/zip/5120be9b3704a724ff0205b750d3cb409b62869b)
and run `mix run --no-start scripts/check_xslt_conformance.exs /path/to/xalan.zip`.
The offline runner verifies SHA-256 and pairs 1,690 `conf-gold` output files
with same-stem XML and XSL inputs. Seven outputs lack matching inputs.
The resolver only reads archive fixtures. XML and XSL inputs are passed
through as original bytes. The runner loads the supplied `.param` language
settings for three sorting cases. Expected bytes are unchanged.

HTML and text require exact bytes. XML also accepts equivalent parsed
trees when the wire encodings agree. Tree comparison ignores the rest of
the declaration, prefix spelling, attribute order,
namespace declarations and CDATA boundaries. Each run verifies both
profiles against separate lists of case names and outcomes in
`scripts/fixtures/`.

| 0.25.0 profile | Matched | Gaps | Baseline |
| --- | ---: | ---: | --- |
| Default options | 1,568 | 122 | `xslt-default-gaps.txt` |
| `compatibility: :xalan` and explicit permission for raw output | 1,643 | 47 | `xslt-gaps.txt` |
| Default with `dtd: :internal` | 1,589 | 101 | Default plus `xslt-internal-dtd.txt` |
| Xalan with raw output and `dtd: :internal` | 1,664 | 26 | Xalan plus `xslt-internal-dtd.txt` |

Use `--internal-dtd` for the last two profiles. The ordinary runs retain
the 0.24.0 results. With internal DTDs enabled, both profiles match 20
additional ID cases and one entity case. Seven external declarations
and one notation still fail. The runner checks each of the 29 DTD cases
against its reviewed outcome. Other differences include legacy encodings,
serialization details, stylesheet diagnostics and vendor information.

Any change fails the check. Use `--list` to inspect compatibility gaps,
`--list --defaults` to see the default gaps or `--strict` to fail on any
gap in the selected profile. Separate checks verify the precise error
codes for 30 invalid decimal-format stylesheets and five document-related
cases. These cases are excluded from the 1,690 output comparisons.
