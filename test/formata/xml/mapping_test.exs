defmodule Formata.XML.MappingTest do
  use ExUnit.Case, async: true

  alias Formata.Error
  alias Formata.XML
  alias Formata.XML.Mapping

  doctest Mapping

  @xml ~S(<?xml version="1.0" standalone="no"?><?before?><p xmlns="urn:r" xmlns:x="urn:x" x:a="&#9;" b="2">before<x:comment/>middle<x:comment/><p xmlns="">none</p><!--note--><![CDATA[raw<]]><?mark x?>after</p><!--end-->)

  test "ordered map survives strict JSON in both directions, including namespace resets" do
    assert {:ok, doc} = XML.decode(@xml)
    assert {:ok, map} = Mapping.to_map(doc)
    assert map["declaration"] == %{"version" => "1.0", "encoding" => nil, "standalone" => false}
    assert map["prolog"] == [%{"pi" => "before", "data" => ""}]
    assert map["epilog"] == [%{"comment" => "end"}]

    assert map["root"]["attributes"] == [
             ["xmlns", "urn:r"],
             ["xmlns:x", "urn:x"],
             ["x:a", "\t"],
             ["b", "2"]
           ]

    assert [
             "before",
             %{"element" => "x:comment"},
             "middle",
             %{"element" => "x:comment"},
             %{"element" => "p", "attributes" => [["xmlns", ""]]},
             %{"comment" => "note"},
             %{"cdata" => "raw<"},
             %{"pi" => "mark", "data" => "x"},
             "after"
           ] = map["root"]["children"]

    assert {:ok, json} = Formata.convert(@xml, :xml, :json, transforms: [&Mapping.to_map/1])
    assert {:ok, ^map} = Formata.decode(json, :json)
    assert {:ok, ^doc} = Mapping.from_map(map)
    assert {:ok, xml} = Formata.convert(json, :json, :xml, transforms: [&Mapping.from_map/1])
    assert {:ok, ^doc} = XML.decode(xml)
  end

  test "strict imports reject unknown keys, wrong data types, invalid nodes and misplaced content" do
    assert {:ok, doc} = XML.decode("<r/>")
    assert {:ok, map} = Mapping.to_map(doc)

    for invalid <- [
          %{},
          doc,
          Map.put(map, "extra", 1),
          Map.delete(map, "root"),
          Map.put(map, "declaration", %{"version" => "1.0"}),
          put_in(map, ["root", "extra"], nil),
          put_in(map, ["root", "attributes"], [["k", 42]]),
          put_in(map, ["root", "children"], ["x" | false]),
          put_in(map, ["root", "children"], [%{"pi" => "t", "data" => "", "unknown" => nil}]),
          put_in(map, ["root", "children"], [%{"comment" => "--"}]),
          put_in(map, ["root", "children"], [%{"cdata" => "]]>"}]),
          put_in(map, ["root", "children"], [<<255>>]),
          Map.put(map, "epilog", ["text"]),
          Map.put(map, "prolog", [map["root"]])
        ] do
      assert {:error, [%Error{kind: :transform, format: :xml}]} = Mapping.from_map(invalid)
    end

    assert {:error, [%Error{path: ["root", "children", 0]}]} =
             Mapping.from_map(put_in(map, ["root", "children"], [false]))

    assert {:error, [%Error{kind: :transform}]} = Mapping.to_map(map)
    assert {:error, [%Error{kind: :transform}]} = Mapping.to_map(%{doc | root: nil})
  end

  test "namespace resolution rejects collisions before pairs become ordinary attributes" do
    assert {:ok, doc} = XML.decode("<x/>")
    assert {:ok, map} = Mapping.to_map(doc)

    for attrs <- [
          [["a", "1"], ["a", "1"]],
          [["xmlns:p", "urn:p"], ["xmlns:p", "urn:q"]],
          [["xmlns:p", "urn:p"], ["xmlns:q", "urn:p"], ["p:a", "1"], ["q:a", "2"]]
        ] do
      assert {:error, [%Error{kind: :transform, code: :duplicate_attribute}]} =
               Mapping.from_map(put_in(map, ["root", "attributes"], attrs))
    end

    assert {:error, [%Error{kind: :transform, code: :unbound_prefix}]} =
             Mapping.from_map(put_in(map, ["root", "element"], "q:x"))
  end

  test "namespace declarations may be interleaved on input and are canonicalized on export" do
    assert {:ok, doc} = XML.decode("<r/>")
    assert {:ok, map} = Mapping.to_map(doc)

    pairs = [
      ["z:key", "first"],
      ["xmlns:z", "urn:z"],
      ["b", "second"],
      ["xmlns", "urn:r"],
      ["xmlns:a", "urn:a"]
    ]

    assert {:ok, imported} = Mapping.from_map(put_in(map, ["root", "attributes"], pairs))
    assert imported.root.name.uri == "urn:r"
    assert hd(imported.root.attributes).name.uri == "urn:z"
    assert {:ok, canonical} = Mapping.to_map(imported)

    assert canonical["root"]["attributes"] == [
             ["xmlns", "urn:r"],
             ["xmlns:a", "urn:a"],
             ["xmlns:z", "urn:z"],
             ["z:key", "first"],
             ["b", "second"]
           ]
  end

  test "transformation errors point into the original map, including interleaved attribute pairs" do
    assert {:ok, doc} = XML.decode("<r><inner/></r>")
    assert {:ok, map} = Mapping.to_map(doc)
    [inner] = map["root"]["children"]
    pairs = [["id", "1"], ["xmlns:p", "urn:p"], ["p:attr", <<0>>]]
    path = ["root", "children", 0]

    for {child, suffix} <- [
          {%{"comment" => "--"}, []},
          {%{"cdata" => "]]>"}, []},
          {%{"pi" => "XmL", "data" => ""}, []},
          {%{inner | "children" => [""]}, ["children", 0]},
          {%{inner | "children" => ["first", "second"]}, ["children", 1]},
          {%{inner | "element" => "bad name"}, ["element"]},
          {%{inner | "element" => "bad:prefix"}, ["element"]},
          {%{inner | "attributes" => pairs}, ["attributes", 2]},
          {%{inner | "attributes" => [["xmlns", <<0>>]]}, ["attributes"]},
          {%{inner | "attributes" => [["bad:prefix", "value"]]}, ["attributes"]},
          {%{inner | "children" => [%{"comment" => "bad-"}]}, ["children", 0]}
        ] do
      expected = path ++ suffix

      assert {:error, [%Error{kind: :transform, path: ^expected}]} =
               Mapping.from_map(put_in(map, ["root", "children"], [child]))
    end

    assert {:error, [%Error{path: ["epilog", 0]}]} =
             Mapping.from_map(Map.put(map, "epilog", [%{"comment" => "bad-"}]))
  end

  test "the same XML budgets apply to export and import, including escaped byte size" do
    xml = ~S(<r id="one">&amp;<s/></r>)
    assert {:ok, doc} = XML.decode(xml)
    opts = [max_bytes: byte_size(xml), max_nodes: 3, max_depth: 1, max_attributes: 1]
    assert {:ok, map} = Mapping.to_map(doc, opts)
    assert {:ok, ^doc} = Mapping.from_map(map, opts)

    for {limit, max} <- opts do
      smaller = [{limit, max - 1}]

      for result <- [Mapping.to_map(doc, smaller), Mapping.from_map(map, smaller)] do
        assert {:error,
                [%Error{kind: :transform, code: :limit_exceeded, details: %{limit: ^limit}}]} =
                 result
      end
    end

    assert {:error, [%Error{kind: :transform, code: :invalid_option}]} =
             Mapping.from_map(map, max_nodes: -1)

    # The failing leaf must not be visited after the parent's depth limit.
    too_deep =
      put_in(map, ["root", "children"], [
        %{"element" => "x", "attributes" => [], "children" => [nil]}
      ])

    assert {:error, [%Error{code: :limit_exceeded, details: %{limit: :max_depth}}]} =
             Mapping.from_map(too_deep, max_depth: 0)
  end
end
