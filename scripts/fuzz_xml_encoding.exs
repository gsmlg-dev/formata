# MIX_ENV=test mix run --no-start scripts/fuzz_xml_encoding.exs --seed 2400 --cases 1000
defmodule Formata.XMLEncodingFuzz do
  alias Formata.XML
  alias Formata.XML.Stream, as: S

  # Use OTP's encoder independently of the XML transport decoder.
  @encodings [
    {"UTF-8", :utf8, "", <<0xFF>>},
    {"UTF-8", :utf8, "\uFEFF", <<0xC0>>},
    {"UTF-16", {:utf16, :little}, <<255, 254>>, <<0, 220>>},
    {"UTF-16", {:utf16, :big}, <<254, 255>>, <<220, 0>>},
    {"UTF-16LE", {:utf16, :little}, "", <<0, 220>>},
    {"UTF-16BE", {:utf16, :big}, "", <<220, 0>>},
    {"ISO-8859-1", :latin1, "", <<0>>},
    {"US-ASCII", :latin1, "", <<128>>}
  ]
  @query "//i | //i/@a | //i/text() | //comment()"

  def run(args) do
    {opts, []} = OptionParser.parse!(args, strict: [seed: :integer, cases: :integer])
    seed = Keyword.get(opts, :seed, 2400)
    cases = Keyword.get(opts, :cases, 1000)
    if cases < 1, do: raise(ArgumentError, "--cases must be positive")
    {:ok, plan} = S.compile_xpath(@query)

    Enum.each(1..cases, fn n ->
      :rand.seed(:exsss, {seed, n, 24})
      check(Enum.at(@encodings, rem(n - 1, length(@encodings))), plan, seed, n)
    end)

    IO.puts("XML encoding seed=#{seed} cases=#{cases}")
    IO.puts("#{cases} encoded trees, streams and XPath selections matched UTF-8")
    IO.puts("#{cases} invalid units and #{cases} truncated documents matched terminal errors")
  end

  defp check({name, encoding, bom, bad}, plan, seed, n) do
    encode = fn text -> :unicode.characters_to_binary(text, :utf8, encoding) end
    label = Enum.random([name, String.downcase(name, :ascii)])
    space = Enum.random([" ", "\r\n", "\t", "  "])
    head = "<?xml version='1.0'#{space}encoding = '#{label}'?>"

    child = fn ->
      value = value(name)
      "<i a='#{value}'>#{value}<![CDATA[#{value}]]>&#x1F984;<!--note--></i>"
    end

    prefix =
      "<r>" <> Enum.map_join(1..:rand.uniform(5), fn _ -> child.() end) <> "\r\n" <> value(name)

    suffix = "end</r>"
    reference = String.replace(head, label, "UTF-8") <> prefix <> suffix
    start = bom <> encode.(head <> prefix)
    wire = start <> encode.(suffix)
    chunks = split(wire)

    {:ok, doc} = XML.decode(reference)
    {:ok, ^doc} = XML.decode(wire, max_bytes: byte_size(wire))
    expected = Enum.to_list(S.decode_stream([reference]))
    true = Enum.to_list(S.decode_stream(chunks)) == expected
    {:ok, nodes} = XML.xpath(doc, @query)
    true = Enum.to_list(S.xpath(chunks, plan)) == Enum.map(nodes, &{:ok, &1})

    offset = byte_size(start)
    damaged = start <> bad <> encode.(suffix)
    {:error, [%{code: :invalid_character, location: %{offset: ^offset}}]} = reject(damaged, plan)
    reject(binary_part(wire, 0, :rand.uniform(byte_size(wire)) - 1), plan)
  catch
    kind, error ->
      IO.puts(:stderr, "Reproduce #{name} trial #{n} with --seed #{seed} --cases #{n}")
      :erlang.raise(kind, error, __STACKTRACE__)
  end

  defp value(name) do
    common = ["x", "AB", "\r", "\n", "\r\n", " ", "&amp;", "&#xD;"]

    chars =
      case name do
        "US-ASCII" -> common
        "ISO-8859-1" -> common ++ ["é", "À", "ÿ"]
        _ -> common ++ ["é", "雪", "𝄞", "😺", "\uFEFF"]
      end

    Enum.map_join(1..:rand.uniform(8), fn _ -> Enum.random(chars) end)
  end

  defp reject(wire, plan) do
    chunks = split(wire)
    {:error, [_]} = error = XML.decode(wire)
    ^error = List.last(Enum.to_list(S.decode_stream(chunks)))
    ^error = List.last(Enum.to_list(S.xpath(chunks, plan)))
    error
  end

  defp split(wire) do
    Stream.unfold(wire, fn
      "" ->
        nil

      data ->
        size = min(byte_size(data), :rand.uniform(23))
        <<chunk::binary-size(^size), rest::binary>> = data
        {chunk, rest}
    end)
    |> Enum.to_list()
  end
end

Formata.XMLEncodingFuzz.run(System.argv())
