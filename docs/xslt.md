# XSLT 1.0 transformations

Use `Formata.XML.transform/3` for a single transformation or
`Formata.XML.XSLT.compile/2` to prepare a stylesheet once. Pass the compiled
value or the original stylesheet to `Formata.XML.XSLT.transform/3`. The first
argument is always the source document. Both inputs accept UTF-8 XML,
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
XML document for further queries or schema validation. This API and XML serialization
require a single document element and allow comments and processing
instructions around it. The XML serializer escapes text and attributes and
emits a UTF-8 XML declaration by default.

## Supported subset

The implementation follows the [XSLT 1.0 recommendation](https://www.w3.org/TR/1999/REC-xslt-19991116/)
for the following operations.

| Area | Behavior |
| --- | --- |
| Stylesheet | `xsl:stylesheet` or `xsl:transform` with `version="1.0"`. Prefixes are resolved at each instruction. |
| Matching | Root, relative and absolute paths, `/`, `//`, child and attribute steps, node tests, wildcards, predicates and pattern unions. Parenthesized expressions and explicit axes other than child and attribute are allowed only in predicates. Each union branch has its own default priority. Explicit priorities override defaults. The last rule wins a tie. |
| Dispatch | `xsl:apply-templates` with optional selection and mode, named `xsl:call-template` and built-in rules. The built-in rules process children in the current mode, emit attribute and text values, and ignore comments and processing instructions. |
| Bindings | Global and local `xsl:variable`, global and template `xsl:param`, and `xsl:with-param`. Select expressions retain their XPath value types. Content bindings expose their string value to XPath and preserve their nodes for direct `xsl:copy-of`. |
| Control flow | `xsl:if`, `xsl:choose`, `xsl:when`, `xsl:otherwise` and `xsl:for-each`. |
| Sorting | Up to 32 leading `xsl:sort` instructions per iteration or template application. Text uses Unicode code point order. Numeric keys use XPath conversion. Order and data type are static. Ties preserve document order. |
| Construction | Literal result elements, `xsl:element`, `xsl:attribute`, `xsl:value-of`, `xsl:text`, `xsl:comment`, `xsl:processing-instruction`, `xsl:copy` and `xsl:copy-of`. Attributes must precede children. A computed attribute cannot declare `xmlns`. Use `{{` and `}}` for literal braces in attribute value templates. |
| Namespaces | XPath unprefixed tests match names without a namespace. Use `exclude-result-prefixes` to omit unused stylesheet bindings. Copying elements retains their in-scope bindings. |
| Whitespace | `xsl:strip-space`, `xsl:preserve-space`, `xml:space` and explicit `xsl:text`. CDATA boundaries are merged before whitespace handling. |
| Output | UTF-8 XML 1.0 (unindented), HTML or text. XML honors `omit-xml-declaration` and `standalone`. |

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
`:kind` (`:include` or `:import`), `:base_uri`, `:location` and `:uri`. No callback
or external document is retained for runtime resolution. The default
64-document limit counts the principal stylesheet and each reference.
The byte budget covers the expanded graph. Cycles are errors.

Includes have their caller's precedence. Each import has lower precedence
than its parent and later imports outrank earlier ones. `xsl:apply-imports`
searches the imported subtree of the current template. Template priority
and reverse declaration order break ties within a precedence level.

- `xsl:key` declarations with the same expanded name contribute to one
  per-transformation index. `key()` accepts scalar or node-set lookups
  and returns unique nodes in document order. `current()` keeps the outer
  evaluation node inside XPath predicates.
- `xsl:attribute-set` supports composition through `use-attribute-sets` on
  other sets, literal elements, `xsl:element` and `xsl:copy`. Explicit
  attributes take precedence over attributes from sets.
- `xsl:number` supports `single`, `multiple` and `any`, `count`, `from`,
  explicit values, decimal grouping, Latin letters and Roman numerals.
  Locale-specific numbering alphabets are unsupported.

## Output methods

Use `<xsl:output method="text"/>` to concatenate descendant text in document
order without escaping or markup. The result can be empty. Use
`<xsl:output method="html"/>` for HTML void elements, boolean attributes,
UTF-8 URI escaping and charset metadata in the head. HTML is compact.
Indentation is a hint. HTML preserves raw script and style content, so
sanitize untrusted data before using it in these contexts. HTML and text
can serialize a sequence of results.

Without an explicit method, an unqualified first element named `html`
(case insensitive) selects HTML if all preceding text is XML whitespace.
Otherwise Formata uses XML. Set the method explicitly for HTML-only options.
`generate-id(nodes)` returns a transformation-local identifier for the
first node in document order or the empty string for an empty node-set.

## Scope and limits

Unsupported features include non-UTF-8 output, locale-sensitive
sorting, standalone namespace node copying, extension instructions and
`document()`. There is no implicit file access, network resolution, DTD
processing, dynamic code execution or option to turn off output escaping.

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
The resolver only reads archive fixtures. ISO-8859-1 XML inputs are
transcoded to UTF-8. The expected bytes are unchanged.

HTML and text require exact bytes. XML also accepts equivalent parsed
trees, ignoring the declaration, prefix spelling, attribute order,
namespace declarations and CDATA boundaries. The 0.15.0 baseline matches
1,365 cases. All 325 gaps (including unsupported features and disabled
DTDs) are tracked by name and outcome in `scripts/fixtures/xslt-gaps.txt`.
Any change fails the check. Use `--list` to inspect the gaps or `--strict`
to fail on every remaining gap.
