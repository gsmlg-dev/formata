# XSD 1.0 regression checks

Formata 0.16 compares the same 31 catalog names against two snapshots.
The revised XSD 1.0 selection matches **38,883 of 38,900** outcomes, with
zero unexpected acceptances. The two June 2007 profiles retain their old
verdicts for reproducibility. They still record unexpected acceptances.

Run these optional checks from a Formata source checkout. The
[W3C XML Schema Test Suite](https://www.w3.org/XML/2004/xml-schema-test-suite/)
is distributed separately under the terms in its `suite.xml`. Download the
archive for the chosen profile once. Neither `mix test` nor the runner
downloads anything.

## Revised W3C catalogs

The [W3C repository snapshot](https://github.com/w3c/xsdtests/tree/7bc3365c652a322f3d762021b3879eb92dae7e30)
contains both XSD 1.0 and 1.1 verdicts. The runner uses XSD 1.0 only.

```sh
rev=7bc3365c652a322f3d762021b3879eb92dae7e30
curl -fsSLo /tmp/xsdtests.tar.gz "https://codeload.github.com/w3c/xsdtests/tar.gz/$rev"
MIX_ENV=test mix run --no-start scripts/check_xsd_conformance.exs --updated /tmp/xsdtests.tar.gz
```

The runner requires SHA-256
`2aeff935632a3a13967fbe3d9a99a874de4bad7d9dde2987ac7adcc517b603ab`.
The revised profile selects one entry document per schema and checks
accepted or stable tests with an unambiguous valid or invalid verdict.
Both the test and its expected result must apply to 1.0. For the eight
Unicode-dependent cases it selects the Unicode 6.0.0 expectation. This
does not pin the runtime Unicode tables. Queried, disputed, submitted,
indeterminate and 1.1-only tests are outside this selection. The three
selection fingerprints cover 2,558, 5,104 and 31,238 verdicts respectively.

The revised profile uses the standard lexical mode, the offline location
and root-type rules described below for `--legacy`, and
`Formata.Schema.XMLSchema.xml_namespace_schema/0` for locationless imports
of the XML namespace. The latter is an explicit resolver choice. It supplies
the attributes and group defined by [xml.xsd](https://www.w3.org/2001/xml.xsd).
A schema cannot trigger network access.

| Expected | Matched | Unexpectedly accepted | Unexpectedly rejected | Unassessed | Blocked |
| --- | ---: | ---: | ---: | ---: | ---: |
| Valid schema | 10,898 | 0 | 1 | 0 | 0 |
| Invalid schema | 3,301 | 0 | 0 | 10 | 0 |
| Valid instance | 13,815 | 0 | 2 | 0 | 0 |
| Invalid instance | 10,869 | 0 | 0 | 3 | 1 |
| Total | 38,883 | 0 | 3 | 13 | 1 |

The remaining 17 differences are tracked in
[`xsd-gaps-updated.txt`](https://github.com/gsmlg-dev/formata/blob/v0.16.0/scripts/fixtures/xsd-gaps-updated.txt).

* `particlesZ001` is a disputed interpretation of a repeating particle
  restriction. Formata rejects the schema, blocking the instance. The
  catalog notes the different treatment under XSD 1.1.
* `attP031.i` supplies a prohibited attribute with its fixed value.
  Formata, JDK 21 and libxml2 reject the instance. The 2007 expectation
  agrees with these validators.
* `reZ006i.i` assumes XML 1.0 Fifth Edition name characters for `\c`.
  Formata uses the Second Edition referenced by XSD 1.0.
* Seven inputs contain malformed XML. Three redefinitions reference an
  unavailable original. Three more schemas reference missing declarations
  before reaching an unimported namespace. All 13 remain unassessed.

## Historical catalogs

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

### Selection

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

### Profiles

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

### Reading the results

A successful run reproduces the reviewed gap list for its profile.
Use `--strict` to require every selected verdict to match. These checks cover a subset of XSD conformance.

| Selection | Standard matches | Legacy matches | Selected |
| --- | ---: | ---: | ---: |
| 0.9 | 2,520 | 2,540 | 2,562 |
| 0.10 additions | 4,520 | 4,571 | 4,572 |
| Through 0.10 | 7,040 | 7,111 | 7,134 |
| 0.12 additions | 31,061 | 31,154 | 31,192 |
| Total | 38,101 | 38,265 | 38,326 |

The standard profile has 225 gaps. The legacy profile has 61.

| Profile | Expected | Matched | Unexpectedly accepted | Unexpectedly rejected | Unassessed | Blocked |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| Standard | Valid schema | 10,848 | 0 | 66 | 32 | 0 |
| Standard | Invalid schema | 2,705 | 4 | 0 | 14 | 0 |
| Standard | Valid instance | 13,701 | 0 | 36 | 0 | 33 |
| Standard | Invalid instance | 10,847 | 5 | 0 | 3 | 32 |
| Standard | Total | 38,101 | 9 | 102 | 49 | 65 |
| Legacy | Valid schema | 10,921 | 0 | 21 | 4 | 0 |
| Legacy | Invalid schema | 2,709 | 4 | 0 | 10 | 0 |
| Legacy | Valid instance | 13,765 | 0 | 1 | 0 | 4 |
| Legacy | Invalid instance | 10,870 | 3 | 0 | 3 | 11 |
| Legacy | Total | 38,265 | 7 | 22 | 17 | 15 |

Only a reviewed XSD diagnostic counts as a match for an invalid case.
For example, a malformed XML document counts as unassessed even when
it was expected to be XSD-invalid. Blocked instances could not run
because compilation failed. All selected verdicts remain in the totals.

The standard profile matches six more cases in the original 7,134 than
0.10 did (7,034). All 23,080 selected NIST checks match in both profiles.
Of the 49 unassessed checks in the standard profile, 42 have unavailable
dependencies and seven contain malformed XML.

### Reviewing historical differences

The two snapshots have different test inputs and expectations. The
[revised Microsoft catalogs](https://github.com/w3c/xsdtests/tree/7bc3365c652a322f3d762021b3879eb92dae7e30/msMeta)
explain each historical unexpected acceptance.

| Historical case | Revised status or expectation |
| --- | --- |
| `IDREFS_length006_395`, `NMTOKENS_length006_438` | Valid. A length can restate the inherited minimum of one. |
| `particlesIg004` | Valid. An explicit list of all blocking methods is equivalent to `#all`. |
| `reS51.i`, `reT17.i`, `reT38.i`, `reU6.i` | Valid under the Unicode 6.0.0 expectation. |
| `schA2.i`, `schA7.i` | Indeterminate. Implementations may treat schema location hints differently. |
| `elemZ027_c`, `anyURI_a004_1339.i` | Queried. These verdicts remain open in the revised catalogs. |

The historical totals lost two matches in 0.16. The two list tests above
now follow [XSD Part 2 §4.3.1.4](https://www.w3.org/TR/xmlschema-2/#rf-length).
That rule also rejects a fresh maximum after an exact length in `errF001`,
blocking its instance. The revised catalog marks that schema as queried.
Conversely `stE053` and its instance now match both snapshots because an
XSD 1.0 union permits an `xs:anySimpleType` member. The revised verdicts
also expose two invalid schemas involving URI references, now rejected in
line with [W3C issue 4048](https://www.w3.org/Bugs/Public/show_bug.cgi?id=4048).

Other historical differences include the following.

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
resolved gaps. Review changes by test ID before updating the corresponding
`scripts/fixtures/xsd-gaps*.txt` file.

```sh
MIX_ENV=test mix run --no-start --no-compile scripts/check_xsd_conformance.exs \
  --list /tmp/xsts-2007-06-20.tar.gz > /tmp/xsd-gaps.txt
diff -u scripts/fixtures/xsd-gaps.txt /tmp/xsd-gaps.txt
```
