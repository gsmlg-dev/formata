# XSD 1.0 regression checks

Run these optional checks from a Formata source checkout. The
[W3C XML Schema Test Suite](https://www.w3.org/XML/2004/xml-schema-test-suite/)
is distributed separately under the terms in its `suite.xml`. Download the
June 2007 archive once. Neither `mix test` nor the runner downloads anything.

```sh
curl -fsSLo /tmp/xsts-2007-06-20.tar.gz \
  https://www.w3.org/XML/2004/xml-schema-test-suite/xmlschema2006-11-06/xsts-2007-06-20.tar.gz
MIX_ENV=test mix run --no-start scripts/check_xsd_conformance.exs /tmp/xsts-2007-06-20.tar.gz
MIX_ENV=test mix run --no-start scripts/check_xsd_conformance.exs --legacy /tmp/xsts-2007-06-20.tar.gz
```

The runner checks SHA-256
`902176b25e4111cf96b08663107521a4992e8ea67aad6b815592a6a5b4b9ea06`
before decompressing the archive. It loads the catalog into a private
in-memory table. Resolution is by exact key. No URI in a test can trigger
filesystem or network access.

## Selection

Three independent selections cover 31 XSD 1.0 Second Edition catalogs.
Each selection has a pinned fingerprint covering all test IDs and expected
verdicts. The first two selections retain the same 7,134 verdicts as 0.10.

| Selection | Contributor | Catalogs | Schemas | Instances |
| --- | --- | --- | ---: | ---: |
| 0.9 | Sun | CType, IdConstrDefs, Schema, Wildcard | 90 | 116 |
| 0.9 | Microsoft | ComplexType, IdentityConstraint, Schema, Wildcards | 1,776 | 580 |
| 0.10 additions | Sun | ElemDecl, Notation | 240 | 245 |
| 0.10 additions | Microsoft | Element, Notations, Regex | 2,518 | 1,569 |
| 0.12 additions | NIST | NISTXMLSchemaDatatypes | 3,938 | 19,142 |
| 0.12 additions | Sun | suntest, AGroupDef, AttrDecl, AttrUse, MGroup, MGroupDef, SType | 349 | 558 |
| 0.12 additions | Microsoft | Additional, Annotations, AttributeGroup, Attribute, DataTypes, Errata10, Group, ModelGroups, Particles, SimpleType | 4,758 | 2,447 |
| Total | | | 13,669 | 24,657 |

Each group must have one accepted schema test with one entry document.
That schema may include, import or redefine other schemas. The runner
checks every accepted instance in the group. It excludes groups without
a schema test, queried tests and groups with multiple entry documents.
The Boeing catalog has no qualifying group.

The runner streams catalog groups with a limit of 500,000 nodes per
catalog and permits 120,000 nodes and 2,048 attributes per element when
reading instances. Library defaults are unchanged.

## Profiles

The standard profile uses the library defaults for lexical interpretation
and root declarations. The resolver returns an error for references outside
the catalog. Instance schema location hints are ignored.

The `--legacy` profile uses the same checks and verdicts with these options.

* Compile with `lexical_mode: :legacy` for Unicode 3.2.0 character categories,
  historical regular expression syntax and trailing dashes in `xs:gMonth`.
* Return `:unavailable` on catalog misses. References to missing declarations
  still fail compilation. An unresolved reference following a catalog miss
  is unassessed, including when rejection was expected.
* Pass supplementary documents named in the instance root's schema location
  hints to `:schema_locations` only when they exist in the pinned archive.
  This can supply declarations for wildcards. A hint cannot replace an
  already loaded namespace. The schema test is assessed independently.
* Permit an undeclared root with an explicit `xsi:type` by passing
  `allow_xsi_type_root: true` during validation.

The library options are independent. The compiler option `:lexical_mode`
alone does not change the resolver or instance validation policy.

## Reading the results

A successful run reproduces the reviewed gap list for its profile.
Use `--strict` to require every selected verdict to match. Neither profile
establishes full XSD conformance.

| Selection | Standard matches | Legacy matches | Selected |
| --- | ---: | ---: | ---: |
| 0.9 | 2,520 | 2,540 | 2,562 |
| 0.10 additions | 4,520 | 4,571 | 4,572 |
| Through 0.10 | 7,040 | 7,111 | 7,134 |
| 0.12 additions | 31,063 | 31,156 | 31,192 |
| Total | 38,103 | 38,267 | 38,326 |

The standard profile has 223 gaps. The legacy profile has 59.

| Profile | Expected | Matched | Unexpectedly accepted | Unexpectedly rejected | Unassessed | Blocked |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| Standard | Valid schema | 10,848 | 0 | 66 | 32 | 0 |
| Standard | Invalid schema | 2,707 | 2 | 0 | 14 | 0 |
| Standard | Valid instance | 13,701 | 0 | 36 | 0 | 33 |
| Standard | Invalid instance | 10,847 | 5 | 0 | 3 | 32 |
| Standard | Total | 38,103 | 7 | 102 | 49 | 65 |
| Legacy | Valid schema | 10,921 | 0 | 21 | 4 | 0 |
| Legacy | Invalid schema | 2,711 | 2 | 0 | 10 | 0 |
| Legacy | Valid instance | 13,765 | 0 | 1 | 0 | 4 |
| Legacy | Invalid instance | 10,870 | 3 | 0 | 3 | 11 |
| Legacy | Total | 38,267 | 5 | 22 | 17 | 15 |

Only a reviewed XSD diagnostic counts as a match for an invalid case.
For example, a malformed XML document counts as unassessed even when
it was expected to be XSD-invalid. Blocked instances could not run
because compilation failed. All selected verdicts remain in the totals.

The standard profile matches six more cases in the original 7,134 than
0.10 did (7,034). All 23,080 selected NIST checks match in both profiles.
Of the 49 unassessed checks in the standard profile, 42 have unavailable
dependencies and seven contain malformed XML.

Examples of differences worth retaining for review include the following.

* The standard profile uses current Unicode general categories, enforces
  XSD 1.0 Second Edition range syntax and expects `--MM` for `xs:gMonth`.
  These choices differ from older fixtures. Legacy mode matches all
  selected regular expression catalog checks.
* The schema tests for `NMTOKENS_minLength001_1464` and
  `positiveInteger_maxExclusive001_1834` expect weaker or incompatible
  bounds on built-in types. Formata enforces inherited facets in both
  profiles. See [XSD Part 2, §§4.3.2.4 and 4.3.10.4](https://www.w3.org/TR/xmlschema-2/).
* `ms.Schema/schA2/schA2.i` expects rejection. Both profiles use the
  supplied entry schema despite an instance hint for the same namespace.
  In the legacy profile, loading a different namespace in
  `ms.Schema/schA7/schA7.i` also yields an unexpected acceptance.
* Other gaps include schema documents for the schema vocabulary itself,
  unavailable imports, and conservative checks of particle restrictions.

The runner reports changes on standard error and fails for both new and
resolved gaps. Review changes by test ID before updating either
`scripts/fixtures/xsd-gaps.txt` or `scripts/fixtures/xsd-gaps-legacy.txt`.

```sh
MIX_ENV=test mix run --no-start --no-compile scripts/check_xsd_conformance.exs \
  --list /tmp/xsts-2007-06-20.tar.gz > /tmp/xsd-gaps.txt
diff -u scripts/fixtures/xsd-gaps.txt /tmp/xsd-gaps.txt
```
