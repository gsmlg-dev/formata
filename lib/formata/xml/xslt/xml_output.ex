defmodule Formata.XML.XSLT.XMLOutput do
  @moduledoc false

  alias Formata.XML.{Element, Encoder}
  alias Formata.XML.XSLT.{Encoding, Expression, Result}
  import Formata.XML.XSLT, only: [fail: 2]

  @cdata "cdata-section-elements"

  # XSLT 1.0 §16.1. Resolve each list with its declaration's prefix bindings
  # (including the default namespace) before merging across import ranks.
  def merge(previous, attrs, scope) do
    {names, attrs} = Map.pop(attrs, @cdata)
    output = Map.merge(previous, attrs)

    if names do
      keys = String.split(names, [" ", "\t", "\r", "\n"], trim: true)

      set =
        Enum.reduce(keys, output[@cdata] || MapSet.new(), fn qname, set ->
          name = Expression.name(qname, :element, nil, scope)
          MapSet.put(set, {name.uri, name.local})
        end)

      Map.put(output, @cdata, set)
    else
      output
    end
  end

  # XSLT 1.0 §16.1 permits external parsed entities. The document API
  # still requires one root, as does the default transformation profile.
  def result(items, output, :xalan) do
    case Enum.filter(items, &is_struct(&1, Element)) do
      [_] ->
        if Enum.any?(items, &(is_binary(&1) or match?({:raw, _}, &1))),
          do: fragment(items, output),
          else: Result.document(items, output)

      _ ->
        fragment(items, output)
    end
  end

  def result(items, output, :strict), do: Result.document(items, output)

  defp fragment(items, output) do
    if output["doctype-system"], do: fail(:invalid_result, "XML doctype requires one root")
    {:fragment, Result.declaration(output), items}
  end

  def serialize(doc, output, limits, mode, config) do
    # The tree API can also be used with HTML and text stylesheets. Their
    # serialization settings do not apply to validation of a document.
    output = if output["method"] in ["html", "text"], do: %{}, else: output

    encoding = if mode == :binary, do: output["encoding"] || "UTF-8", else: "UTF-8"

    layout = %{
      doctype: if(is_struct(doc), do: doctype(doc.root.name, output)),
      encoding: encoding,
      declaration_break: config.compatibility == :xalan and encoding != "UTF-8",
      repertoire: if(mode == :binary, do: Encoding.repertoire(output)),
      allow_raw: config.allow_raw,
      indent: output["indent"] == "yes",
      cdata: output[@cdata],
      preserve: false,
      lines: false,
      raw_text: false
    }

    with {:ok, data} <- Encoder.encode_result(doc, limits, layout) do
      {:ok, if(mode == :document, do: doc, else: IO.iodata_to_binary(data))}
    end
  end

  # Only the external identifier is serialized. No DTD is parsed or fetched.
  defp doctype(name, %{"doctype-system" => system} = output) do
    tag = if name.prefix, do: [name.prefix, ":", name.local], else: name.local

    identifier =
      case output["doctype-public"] do
        nil ->
          " SYSTEM "

        public ->
          unless Regex.match?(~r/\A[A-Za-z0-9 \r\n'()+,.\/:=?\;!*#@$_%\-]*\z/, public),
            do: fail(:invalid_result, "invalid XML public identifier")

          [" PUBLIC \"", public, "\" "]
      end

    quote =
      cond do
        String.contains?(system, ["<", ">", "#", "\r"]) ->
          fail(:invalid_result, "invalid XML system identifier")

        not String.contains?(system, "\"") ->
          "\""

        not String.contains?(system, "'") ->
          "'"

        true ->
          fail(:invalid_result, "unquotable XML system identifier")
      end

    ["<!DOCTYPE ", tag, identifier, quote, system, quote, ">\n"]
  end

  defp doctype(_, _), do: nil
end
