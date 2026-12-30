# MIX_ENV=test mix run --no-start scripts/fuzz_xml_stream.exs --seed 1719 --cases 1000
defmodule Formata.StreamFuzz do
  alias Formata.XML
  alias Formata.XML.Stream, as: XMLStream

  @bindings [namespaces: %{"q" => "urn:f"}]
  @nonstreamable [
    "/",
    "count(//*)",
    "(//i)[1]",
    "//i[last()]",
    "//i[normalize-space()]",
    "//i[@n = $x]",
    "//i[text() = 'x']",
    "//i[parent::*]",
    "//i/..",
    "//i/preceding-sibling::*",
    "//i | //j[last()]",
    "/r/descendant::i[1]",
    "//*[lang('en')]"
  ]

  def run(args) do
    {opts, []} = OptionParser.parse!(args, strict: [seed: :integer, cases: :integer])
    cases = Keyword.get(opts, :cases, 1_000)
    seed = Keyword.get(opts, :seed, 1719)
    if cases < 1, do: raise(ArgumentError, "--cases must be positive")
    IO.puts("Streaming XPath seed=#{seed} cases=#{cases}")

    for expr <- @nonstreamable do
      unopened = Stream.map([nil], fn _ -> raise "read input for unsupported #{expr}" end)
      {:error, [%{code: :not_streamable}]} = error = XMLStream.compile_xpath(expr)
      [^error] = XMLStream.xpath(unopened, expr) |> Enum.to_list()
    end

    counts =
      Enum.reduce(1..cases, %{matches: 0, valid: 0, malformed: 0}, fn index, counts ->
        # Derive each trial independently so the failure index is reproducible.
        :rand.seed(:exsss, {seed, index, 17})
        xml = document()
        query = Enum.map_join(1..:rand.uniform(3), " | ", fn _ -> path() end)
        {:ok, plan} = XMLStream.compile_xpath(query, @bindings)
        original = check(xml, query, plan, index, seed)
        if original == :malformed, do: raise("invalid generated document #{index}")

        counts = %{counts | matches: counts.matches + original}

        case check(mutate(xml), query, plan, index, seed) do
          :malformed -> %{counts | malformed: counts.malformed + 1}
          n -> %{counts | valid: counts.valid + 1, matches: counts.matches + n}
        end
      end)

    IO.puts(
      "#{cases + counts.valid} documents matched the tree evaluator (#{counts.matches} nodes), " <>
        "#{counts.malformed} malformed documents matched parser errors, " <>
        "#{length(@nonstreamable)} unsupported queries rejected before reading"
    )
  end

  defp check(xml, expr, plan, index, seed) do
    chunks = split(xml)
    results = Enum.to_list(XMLStream.xpath(chunks, plan))

    case XML.decode(xml) do
      {:ok, doc} ->
        {:ok, expected} = XML.xpath(doc, expr, @bindings)
        true = results === Enum.map(expected, &{:ok, &1})
        length(expected)

      {:error, [_ | _]} = error ->
        # Earlier matches are provisional. A bad feed can discard that feed's
        # matches but must always leave exactly one terminal parser error.
        {^error, earlier} = List.pop_at(results, -1)
        true = Enum.all?(earlier, &match?({:ok, _}, &1))
        :malformed
    end
  catch
    kind, reason ->
      IO.puts(:stderr, "Reproduce with --seed #{seed} --cases #{index}, trial=#{index}")
      IO.inspect(:stderr, {expr, xml}, label: "XPath and XML", limit: :infinity)
      :erlang.raise(kind, reason, __STACKTRACE__)
  end

  defp document do
    head = pick(["", "<?xml version='1.0'?>", "\uFEFF", "<?p start?><!--c-->"])
    n = :rand.uniform(5)
    items = Enum.map_join(1..n, fn _ -> element(2) end)
    head <> "<r xmlns:p='urn:f'>" <> items <> "</r>" <> pick(["", "<!--end-->", "<?end q?>"])
  end

  defp element(depth) do
    tag = pick(["i", "i", "j", "雪", "p:i", "p:j"])
    ns = pick(["", "", " xmlns='urn:f'", " xmlns=''", " xmlns:p='urn:g'"])
    attrs = pick(["", " n='1'", " n='2' p:key='雪'", " x='&amp;' n='3'", " xml:lang='en'"])
    start = "<#{tag}#{ns}#{attrs}"

    if :rand.uniform(4) == 1 do
      start <> "/>"
    else
      children =
        if depth == 0,
          do: "",
          else: Enum.map_join(1..:rand.uniform(2), fn _ -> element(depth - 1) end)

      start <> ">" <> text() <> children <> text() <> "</#{tag}>"
    end
  end

  defp text do
    pick([
      "",
      "t",
      " 😀雪\r\n",
      "&#x3B1;",
      "<![CDATA[x]]>",
      "<![CDATA[]]>",
      "<!--note-->",
      "<?p v?>",
      "t<![CDATA[y]]>&amp;"
    ])
  end

  defp path do
    prefix = pick(["//", "/r/", "/r//", ".//", "r/", "r//", "/r/*//", "//*/", "//node()/"])
    test = pick(["i", "i", "q:i", "*", "q:*", "雪", "j", "*", "node()"])

    predicate =
      pick([
        "",
        "",
        "[1]",
        "[2]",
        "[@n]",
        "[@n > 1][1]",
        "[position() mod 2 = 1]",
        "[not(@*)]",
        "[count(@*) > 0]",
        "[name()='i']",
        "[@q:key or @x]",
        "[position() < 3][2]",
        "[starts-with(@n,'1')]"
      ])

    suffix =
      pick([
        "",
        "",
        "",
        "/text()",
        "//text()[normalize-space()]",
        "/@*",
        "/@n[. > 1]",
        "/@q:*",
        "//@*",
        "/node()[2]",
        "/comment()",
        "/processing-instruction('p')",
        "/descendant::*",
        "//i[1]",
        "/*"
      ])

    prefix <> test <> predicate <> suffix
  end

  defp mutate(xml) do
    offset = :rand.uniform(byte_size(xml)) - 1
    <<head::binary-size(^offset), byte, tail::binary>> = xml

    case :rand.uniform(7) do
      1 -> head
      2 -> head <> tail
      3 -> head <> <<Bitwise.bxor(byte, 1)>> <> tail
      4 -> head <> <<255>> <> tail
      5 -> xml <> "<extra/>"
      6 -> head <> pick(["&bad;", "\r\n", "</bad>", "<", "😀"]) <> <<byte>> <> tail
      7 -> String.replace(xml, "urn:f", "urn:changed")
    end
  end

  defp split(xml) do
    case :rand.uniform(5) do
      1 -> for <<c <- xml>>, do: <<c>>
      2 -> [xml]
      _ -> split(xml, [""])
    end
  end

  defp split("", chunks), do: Enum.reverse(["" | chunks])

  defp split(data, chunks) do
    size = min(:rand.uniform(37), byte_size(data))
    <<part::binary-size(^size), rest::binary>> = data
    split(rest, [part | chunks])
  end

  defp pick(values), do: Enum.at(values, :rand.uniform(length(values)) - 1)
end

Formata.StreamFuzz.run(System.argv())
