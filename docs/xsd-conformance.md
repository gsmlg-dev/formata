# XSD 1.0 regression checks

Run these optional checks from a Formata source checkout. The
[W3C XML Schema Test Suite](https://www.w3.org/XML/2004/xml-schema-test-suite/)
is distributed separately under the terms in its `suite.xml`. Download the
June 2007 archive once. Neither `mix test` nor the runner downloads anything.

```sh
curl -fsSLo /tmp/xsts-2007-06-20.tar.gz \
  https://www.w3.org/XML/2004/xml-schema-test-suite/xmlschema2006-11-06/xsts-2007-06-20.tar.gz
MIX_ENV=test mix run --no-start scripts/check_xsd_conformance.exs /tmp/xsts-2007-06-20.tar.gz
```

The runner checks SHA-256
`902176b25e4111cf96b08663107521a4992e8ea67aad6b815592a6a5b4b9ea06`
before decompressing the archive. Its resolver looks up exact URIs in an
in-memory map. It never dereferences a file path or a URL from a test document.

## Selection

The runner tracks two selections from 13 XSD 1.0 Second Edition catalogs.
The original selection covers schema composition, complex types, identity
constraints and wildcards. The second adds element declarations, substitution
groups, notations and regular expressions.

| Selection | Contributor | Catalogs | Schemas | Instances |
| --- | --- | --- | ---: | ---: |
| 0.9 | Sun | CType, IdConstrDefs, Schema, Wildcard | 90 | 116 |
| 0.9 | Microsoft | ComplexType, IdentityConstraint, Schema, Wildcards | 1,776 | 580 |
| 0.10 additions | Sun | ElemDecl, Notation | 240 | 245 |
| 0.10 additions | Microsoft | Element, Notations, Regex | 2,518 | 1,569 |
| Total | | | 4,624 | 2,510 |

Each group must have one accepted schema test with one entry document.
That schema may include, import or redefine other schemas. The runner
validates every accepted instance in the group against the compiled entry
schema. This excludes five groups without schema tests, 555 queried schema
tests, 49 groups with multiple entry documents and 34 queried instances in
selected groups. Each selection has its own fingerprint covering all test
IDs and catalog verdicts.

The runner permits 300,000 XML nodes per catalog and 120,000 per instance
to accommodate the largest regex fixtures. Library defaults are unchanged.

## Reading the results

The default command exits successfully when the results reproduce the
reviewed gaps in `scripts/fixtures/xsd-gaps.txt`. Use `--strict` to require
every selected verdict to match. Neither mode establishes full XSD conformance.

The original selection matches 2,515 of 2,562 verdicts, up from 2,414
in 0.9. The new catalogs match 4,519 of 4,572 verdicts. Both totals
include all selected cases, including those with missing prerequisites.

| Expected | Matched | Unexpectedly accepted | Unexpectedly rejected | Unassessed | Blocked |
| --- | ---: | ---: | ---: | ---: | ---: |
| Valid schema | 3,586 | 0 | 27 | 16 | 0 |
| Invalid schema | 980 | 1 | 0 | 14 | 0 |
| Valid instance | 1,331 | 0 | 10 | 0 | 13 |
| Invalid instance | 1,137 | 5 | 0 | 3 | 11 |
| Total | 7,034 | 6 | 37 | 33 | 24 |

Only a reviewed schema or validation diagnostic counts as a match for an
invalid case. Unassessed cases include six unsupported constructs or types,
21 unresolved dependencies and six malformed XML documents. Blocked
instances have no compiled schema.

For example, `ms.Schema/schA2/schA2.i` expects rejection. Formata validates
against the supplied entry schema and ignores the instance's
`xsi:schemaLocation` hint. The unexpected acceptance stays in the baseline.

The regular expression cases include historical Unicode category assignments
and ambiguous uses of unescaped hyphens between character ranges. Formata
uses the runtime Unicode general categories and the XSD 1.0 Second Edition
rules for character ranges. All 709 selected schema and instance checks
containing Unicode block escapes match their expected verdicts.

To inspect differences, run the default command first to compile Formata.
Then print all current gaps to a separate file and compare them by ID.

```sh
MIX_ENV=test mix run --no-start --no-compile scripts/check_xsd_conformance.exs \
  --list /tmp/xsts-2007-06-20.tar.gz > /tmp/xsd-gaps.txt
diff -u scripts/fixtures/xsd-gaps.txt /tmp/xsd-gaps.txt
```

The runner reports changes on standard error and exits unsuccessfully for
both new and resolved gaps. Review each change before editing the baseline.
