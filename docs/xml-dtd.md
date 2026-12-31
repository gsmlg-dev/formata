# Internal XML document types

XML parsing rejects DOCTYPE by default. Use `dtd: :internal` for an XML
document that defines its own elements, attributes or general entities.
No DTD identifier is used to open a file, request a URL or call a resolver.

```elixir
alias Formata.XML

xml = """
<!DOCTYPE catalog [
  <!ELEMENT catalog (item*)>
  <!ELEMENT item (#PCDATA)>
  <!ENTITY unit "kg">
  <!ATTLIST item code ID #REQUIRED measure CDATA "&unit;">
]>
<catalog><item code="tea">Tea</item></catalog>
"""

{:ok, doc} = XML.decode(xml, dtd: :internal)
{:ok, "kg"} = XML.xpath(doc, "string(id('tea')/@measure)")
{:ok, ~s(<catalog><item code="tea" measure="kg">Tea</item></catalog>)} =
  XML.encode(doc)
```

## Inspecting declarations

`doc.doctype` contains a `Formata.XML.DTD.AST`. It is `nil` when the input
has no DOCTYPE. To inspect a standalone UTF-8 declaration, call
`Formata.XML.DTD.parse/2` with the complete `<!DOCTYPE ...>` and no root
element. For other encodings, use the normal XML decoder on the full input.

The ordered declaration list contains one struct per element, entity or
attribute definition. It preserves repeated declarations and the original
quoted values without the delimiters. Offsets in the AST are relative to
the start of DOCTYPE in decoded UTF-8 bytes. Parse errors report offsets
in the original input. An error inside a replacement points to the outer
reference that triggered expansion.

| Declaration | Behavior |
| --- | --- |
| `ELEMENT` | Parses `EMPTY`, `ANY`, mixed content, sequences, choices, nested groups and the occurrence operators `?`, `*`, `+`. |
| `ATTLIST` | Recognizes CDATA, tokenized types, enumeration and notation attribute types. Preserves `#IMPLIED`, `#REQUIRED`, literal and `#FIXED` defaults. |
| Internal `ENTITY` | Supports named general entities, character references and nested, balanced markup in content. |
| Comments and processing instructions | Checked while parsing the subset and omitted from its declaration list. |

Formata checks well-formedness. It does not enforce the root type, element
content models, presence of required attributes, fixed value constraints,
ID uniqueness or IDREF targets. External subsets and external entities
return `:external_entity`. Parameter entities, conditional sections and
notation declarations are unsupported. No unparsed entities are loaded.

## Expansion and defaults

An entity declaration resolves numeric character references once and
retains named references for expansion at the point of use. Each replacement
must contain complete XML content. An entity cannot close its parent or
supply just one half of a tag. Attribute replacements cannot inject markup.
Comments, CDATA and processing instructions preserve literal reference
spelling. A carriage return formed inside replacement CDATA is retained as
text so it can be serialized without losing the character.

The first declaration of an entity or an element/attribute pair wins.
Defaults are processed in declaration order. Referenced entities must
already be declared when the default is read. Explicit attributes take
precedence over defaults, including `#FIXED`. Missing defaults are appended
in declaration order. Tokenized values collapse runs of spaces. Resolution
uses lexical names before namespace expansion, so a default `xmlns`
attribute can establish a binding for the same start tag.

The stream emits `{:doctype, ast}` before the root. Entity content produces
ordinary XML events. XPath and XSLT use `ID` declarations for `id()` when
given a complete document. A detached element lacks this metadata. The
regular XML encoder, canonicalizer and JSON mapping preserve the expanded
content and omit DOCTYPE. Retain the document if ID types are needed later.

For XSD or XSLT, select the option on the call that reads XML bytes.
Compiling a schema or stylesheet with internal DTDs enabled does not
enable them on a later call with another document. XML returned by
application resolvers follows the same input rules on that call.

## Resource limits

| Option | Default | Scope |
| --- | ---: | --- |
| `max_dtd_bytes` | 262,144 | Decoded UTF-8 bytes of the whole DOCTYPE, including delimiters |
| `max_dtd_declarations` | 1,024 | Elements, entities and individual attribute definitions |
| `max_dtd_depth` | 32 | Nested groups in a content model |
| `max_entity_depth` | 16 | Nested user-defined references |
| `max_entity_expansions` | 10,000 | User-defined references, including empty replacements |
| `max_entity_bytes` | 1,048,576 | Sum of UTF-8 replacement sizes and inserted default names and values |

These limits are per document, across all chunks. Each accepts zero.
Declaring a default charges any references in it once. Each insertion
then charges the attribute name and normalized value. Each nested reference
charges its own replacement before parsing, including markup. Cyclic use
returns `:recursive_entity`. Budget errors return `:limit_exceeded` with
the limit name, maximum and observed count.

`max_bytes` counts the original input bytes. Node, attribute and depth
limits apply to expanded content. The stream also checks `max_token_bytes`
on the declaration and each lexical token. Set the entity byte limit to
bound the additional text that can accumulate between markup events.

## Reproducing the checks

From a source checkout with the [W3C XML test archive](https://www.w3.org/XML/Test/xmlts20130923.tar.gz)
and the [Xalan archive](xslt.md#apache-xalan-comparison) available locally,
run the following.

```sh
export MIX_ENV=test
mix test test/formata/xml/dtd*_test.exs
python3 scripts/check_xml_dtd_conformance.py xmlts20130923.tar.gz
mix run --no-start scripts/check_xslt_conformance.exs --internal-dtd xalan.zip
```

The pinned XML selection includes 550 valid documents, 66 well-formed
documents that violate validity constraints, and 541 malformed documents.
It includes three controls with DOCTYPE inside literal sections. The runner
compares whole input and one-byte feeds, checks expanded trees against
Python's ElementTree, compares 232 supplied reference outputs and reparses
serialized XML. The sole known difference is `x-rmt-008b`, which declares
XML version 1.7. Formata accepts a version declaration of 1.0 only.
