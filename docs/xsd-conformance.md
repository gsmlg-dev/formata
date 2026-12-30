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

The profile exercises schema composition, complex types, identity constraints
and wildcards in eight XSD 1.0 Second Edition catalogs.

| Contributor | Catalogs | Schema tests | Instance tests |
| --- | --- | ---: | ---: |
| Sun | CType, IdConstrDefs, Schema, Wildcard | 90 | 116 |
| Microsoft | ComplexType, IdentityConstraint, Schema, Wildcards | 1,776 | 580 |
| Total | | 1,866 | 696 |

Each group must have an accepted schema test with one entry document.
That schema may include or import other schemas. The runner validates every
accepted instance in the group against the compiled entry schema. This
excludes three groups without schema tests, 11 queried schema tests, 48
groups with multiple entry documents and two queried instances in selected
groups. The runner verifies a fingerprint of all 2,562 selected IDs and their
catalog verdicts before compiling any schema.

## Reading the results

The default command exits successfully when the results reproduce the
reviewed gaps in `scripts/fixtures/xsd-gaps.txt`. Use `--strict` to require
every selected verdict to match. Neither mode establishes full XSD conformance.

| Expected | Matched | Unexpectedly accepted | Unexpectedly rejected | Unassessed | Blocked |
| --- | ---: | ---: | ---: | ---: | ---: |
| Valid schema | 1,131 | 0 | 5 | 53 | 0 |
| Invalid schema | 624 | 0 | 0 | 53 | 0 |
| Valid instance | 486 | 0 | 3 | 0 | 23 |
| Invalid instance | 173 | 1 | 0 | 3 | 7 |
| Total | 2,414 | 1 | 8 | 109 | 30 |

Only a reviewed schema or validation diagnostic counts as a match for an
invalid case. Unassessed cases include 86 unsupported constructs or types,
18 unresolved dependencies and five malformed XML documents. Blocked
instances have no compiled schema. All these cases remain in the total.

For example, `ms.Schema/schA2/schA2.i` expects rejection. Formata validates
against the supplied entry schema and ignores the instance's
`xsi:schemaLocation` hint. The unexpected acceptance stays in the baseline.

To inspect differences, run the default command first to compile Formata.
Then print all current gaps to a separate file and compare them by ID.

```sh
MIX_ENV=test mix run --no-start --no-compile scripts/check_xsd_conformance.exs \
  --list /tmp/xsts-2007-06-20.tar.gz > /tmp/xsd-gaps.txt
diff -u scripts/fixtures/xsd-gaps.txt /tmp/xsd-gaps.txt
```

The runner reports changes on standard error and exits unsuccessfully for
both new and resolved gaps. Review each change before editing the baseline.
