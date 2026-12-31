# Inferring XML Schema from examples

Use `Formata.Schema.XMLInference` to generate an XSD 1.0 starting point from
a sample or a nonempty list of samples. Inputs can mix XML binaries in
supported encodings,
`Formata.XML.Document` trees and standalone `Formata.XML.Element` trees.
A standalone root needs the namespace bindings used in its subtree.

```elixir
alias Formata.{Schema, XML}

{:ok, doc} = XML.decode(~s(<stock id="001"><qty>2</qty></stock>))
samples = [doc, ~s(<stock id="002"><qty>4.5</qty><unit>kg</unit></stock>)]

{:ok, xsd_tree} = Schema.infer_xml_schema(samples)
{:ok, xsd_bytes} = XML.encode(xsd_tree)
{:ok, schema} = Schema.xml_schema(xsd_bytes)

:ok = Formata.validate(~s(<stock id="A"><qty>8</qty></stock>), schema)
{:error, [_]} = Formata.validate(~s(<stock id="A"><qty>lots</qty></stock>), schema)
```

Both examples contain `id` and `qty`, making them required. The zero-padded
IDs stay strings. The integer and decimal quantities widen to `xs:decimal`.
The second sample adds an optional `unit` after `qty`.

| Call | Success value inside `{:ok, value}` |
| --- | --- |
| `Schema.infer_xml_schema(samples)` or `XMLInference.infer(samples)` | Editable XSD as an XML document |
| `XMLInference.generate(samples)` | UTF-8 XSD bytes |
| `XMLInference.compile(samples)` | Reusable `Formata.Schema` with the XSD tree in `schema.source` |

Each call constructs the XSD using XML nodes, compiles the resulting document
and verifies every sample before returning success. Reuse the compiled schema
to validate more instances. To refine the contract, edit the XSD and compile
it with `Formata.Schema.xml_schema/2`.

## What the examples imply

- **Names and paths.** Roots must share an expanded name. Prefix aliases
  merge by namespace URI and local name. A field under two different parent
  paths gets two independent declarations. Generated complex types have
  deterministic names such as `Type1`, which can change when the model changes.
- **Presence and repetition.** A child is required when every non-nilled
  occurrence of its parent contains it. It is repeatable with
  `maxOccurs="unbounded"` when any parent contains more than one. An ordinary
  attribute is required when present on every instance of the element,
  including nilled instances.
- **Ordering.** Order constraints between adjacent runs of sibling names
  form a graph. A topological sort gives an `xs:sequence` with lexical
  tie-breaking. Conflicting orders with at most one of each child give an
  `xs:all` group. Conflicting orders with repetitions, such as `a b a`, give
  a repeating `xs:choice`. This allows any order and count of the listed names,
  including zero children if any non-nilled parent had none. The choice
  cannot enforce each child's minimum or maximum independently.
- **Text.** Text and CDATA at the same level concatenate. Comments and
  processing instructions supply no evidence. An element with child elements
  and any non-whitespace direct text across its occurrences uses mixed content.
  Simple content with attributes uses `xs:simpleContent`.
- **Scalar types.** The default `types: :infer` recognizes `true` and `false`,
  unpadded integers, plain decimal notation and valid XSD date, time and
  dateTime values with four-digit years where applicable. `0` and `1` alone
  infer integers. Incompatible types, empty strings, padded identifiers,
  surrounding whitespace and values longer than 256 bytes infer `xs:string`.
  Use `types: :string` to keep every scalar as a string, for example when
  numeric-looking fields are identifiers. Inference never rewrites samples.

Review the generated XSD against independent examples before adopting it.
A field present in every example might be optional in production. The
generator does not guess enumerations, range bounds, keys, defaults,
recursive types, or relationships between optional fields.

## Namespaces and special attributes

The schema targets the root namespace, with local declarations for qualified
and unqualified names. For a root with no namespace only unqualified names
are supported. Additional application namespaces, reserved XML, XSD or XSI
element namespaces, `xsi:type` and application attributes with local name
`xmlns` produce explicit errors. Unused namespace declarations have no effect.

An observed `xsi:nil` makes that declaration nillable. A nilled instance contributes
attribute evidence and no content evidence. Invalid nil values and nonempty
nilled elements fail verification. If an `xml:*` attribute occurs, that type
receives a wildcard accepting attributes in the XML namespace without
checking their names, presence or values. Review that wildcard if attributes
such as `xml:lang` require stricter constraints.

The API performs no file or network I/O. Schema location hints are ignored.
Pass `dtd: :internal` to infer from expanded samples with
[internal DTDs](xml-dtd.md). External entities are unsupported.

## Limits and errors

All three operations accept the same keyword options. Limits are positive
integers, except `max_depth` and `max_attributes` may also be zero.

| Option | Default | Scope |
| --- | ---: | --- |
| `max_samples` | 256 | Input documents |
| `max_bytes` | 16 MiB | All samples combined, using serialized size for ASTs |
| `max_nodes` | 100,000 | All samples combined, including text and miscellaneous nodes |
| `max_depth` | 128 | Per input tree, with root depth zero |
| `max_attributes` | 256 | Per input element, including namespace declarations |
| `max_fields` | 10,000 | Generated element and attribute declarations, including the root and XML attribute wildcards |
| `max_output_bytes` | 16 MiB | Serialized schema |
| `max_operations` | 2,000,000 | Validation of each sample |

The regular XML Schema compiler limits also apply to the generated tree.
Errors use `{:error, [%Formata.Error{} | ...]}`. A sample-specific error
includes its zero-based index in `error.details.sample`. Inspect `error.path`
for the location within that sample and `error.details.limit` for an exhausted
resource limit.
