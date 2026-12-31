# Streaming XPath

Use `Formata.XML.Stream.xpath/3` when a large document contains repeated
records and only selected nodes matter. It accepts an XML binary or an
enumerable of binary chunks. A file stream lets the parser release old
chunks. If you provide one large binary, that binary stays live during
enumeration.

Feed original bytes in any [supported encoding](xml-stability.md#xml-input-encodings).
A chunk boundary may split the BOM, declaration or surrogate pair. The
parser transcodes incrementally and emits UTF-8 strings.

To enable an [internal DTD](xml-dtd.md), pass `dtd: :internal` when starting
the XML stream or calling streaming XPath. The DOCTYPE is one token and
counts toward both `:max_dtd_bytes` and `:max_token_bytes`. Event consumers
receive `{:doctype, ast}` in the prolog. Streaming XPath sees the expanded
elements, attributes and text. The parser retains declaration tables
until the document ends. Entity budgets span all feeds.

```elixir
alias Formata.XML.Stream, as: XMLStream

{:ok, plan} =
  XMLStream.compile_xpath("/f:feed/f:item[@active = 'yes']/@id",
    namespaces: %{"f" => "urn:feed"}
  )

File.stream!("feed.xml", 64 * 1024)
|> XMLStream.xpath(plan,
  max_bytes: 512 * 1024 * 1024,
  max_nodes: 5_000_000,
  max_operations: 50_000_000,
  max_token_bytes: 64 * 1024
)
|> Enum.reduce_while({:ok, 0}, fn
  {:ok, _attribute}, {:ok, count} -> {:cont, {:ok, count + 1}}
  {:error, errors}, _ -> {:halt, {:error, errors}}
end)
```

Each match is an `{:ok, node}` pair. Matches are provisional until successful
end of input. An invalid expression, parse error or exhausted budget emits
one terminal `{:error, errors}`. Handle it before committing a batch of
changes. A bad parser feed can discard matches from that feed. Early
termination such as `Enum.take/2` closes the producer and skips the rest of
the document, including checks for a missing end tag.

## Query scope

`compile_xpath/2` accepts either an XPath string with
`Formata.XML.XPath.compile/2` options, or a previously compiled XPath.
It returns a reusable, immutable streaming plan. You can also pass a
string or an ordinary compiled XPath directly to `xpath/3`. On that call,
`:namespaces` binds prefixes for strings, and `:max_bytes` and
`:max_depth` apply to XML input. Unprefixed names select nodes without a
namespace. Bind an explicit prefix for a default namespace.

| Selection | One-pass behavior |
| --- | --- |
| `/r/item`, `r/item`, `./r/item` | Start from the document. |
| `//p:*`, `/r/descendant::item` | Propagate tests down open elements. Explicit descendant steps cannot take predicates. |
| `//item[@id][2]` | Select the second item with an ID under each parent. Each predicate has its own counter. |
| `//item[position() mod 2 = 1 and @price > 2]` | Evaluate arithmetic and boolean expressions at the start tag. |
| `//item/@*`, `//@id[. != '']` | Return attribute structs in source order. |
| `//item/text()[normalize-space()]` | Join adjacent text and CDATA. Empty runs produce no nodes. |
| `//node()`, `//comment()`, `//processing-instruction('go')` | Match nodes including comments and processing instructions outside the root. |
| `//item \| //item/@id` | Merge overlapping matches once in document order. |

Predicates may use position, literals, simple attribute paths, names and
functions whose arguments are already available. A leaf predicate can use
the leaf's string value. Matching an element cannot depend on its future
children or text. Variables, reverse axes, sibling lookahead, global
filters such as `(//item)[1]`, the document node alone, scalar queries,
`lang()`, `id()` and `last()` are outside this subset. Unsupported
queries fail with `:not_streamable` before opening the producer. For
general queries use `Formata.XML.xpath/3` on a decoded document.

## Memory and limits

The engine splits feeds into at most 8 KiB slices and carries active tests
and counters per open element. It creates a temporary XPath index for a
predicate using only the candidate and its attributes. Completed siblings
are released. A terminal attribute or shallow element can be returned
after the start tag. Text waits for a markup boundary that ends the run.

Element matches default to `result: :subtree`. A selected outer element
retains that subtree until its closing tag. Nested matches reuse the same
nodes and follow the outer element. Selecting the root therefore retains
its whole tree. Use `result: :shallow` for empty-child start tags or select
attributes directly if the subtree can grow arbitrarily. As with regular
XPath, element names retain resolved URIs and only namespace declarations
local to that element. Keep inherited namespace context in mind when
serializing a detached subtree.

| Option | Default | Scope |
| --- | ---: | --- |
| `:max_bytes` | 16 MiB | Original bytes including any BOM |
| `:max_nodes` | 100,000 | XML parser nodes across all chunks |
| `:max_depth` | 128 | Element nesting, root at depth 0 |
| `:max_attributes` | 256 | Per start tag including namespace declarations |
| `:max_operations` | 2,000,000 | Shared path tests, active steps, predicates and string operations |
| `:max_token_bytes` | 16 MiB | UTF-8 bytes of one markup or text token, including unfinished tokens, excluding the BOM |
| `:max_string_bytes` | 16 MiB | XPath strings, selected leaf values and candidate text runs |
| `:max_match_nodes` | 100,000 | Nodes, attributes and namespace declarations per captured outer subtree |
| `:max_match_bytes` | 16 MiB | Payload bytes of names, local declarations and values per captured outer subtree |

Match bytes count the decoded payload. Serialized delimiters, escaping,
inherited bindings and VM overhead are separate. Raw event consumers
using `new/1` or `decode_stream/2` may also set `:max_token_bytes`.
Those APIs keep their existing document-wide byte limit as the only byte
limit unless a token limit is supplied.

## Measuring a large input

Run `MIX_ENV=test mix run --no-start bench/xml_stream.exs`. The script
generates records in batches of 128 and counts all `/r/i/@id` matches.
Each run samples the query process every 128 matches and independently
tracks the largest process memory sample and largest sum of referenced
off-heap binary sizes. Sampling can miss short-lived peaks. Neither column
measures total VM RSS. Results depend on the VM version and allocator.

These measurements used Elixir 1.20.4, OTP 28 and a single scheduler on Linux.

| Records | Input bytes | Sampled process bytes | Sampled binary bytes |
| ---: | ---: | ---: | ---: |
| 10,000 | 440,007 | 692,400 | 6,504 |
| 100,000 | 4,400,007 | 692,200 | 7,208 |
| 1,000,000 | 44,000,007 | 692,288 | 8,616 |
