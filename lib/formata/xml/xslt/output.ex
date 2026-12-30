defmodule Formata.XML.XSLT.Output do
  @moduledoc false

  alias Formata.XML.{Attribute, Comment, Element, Name, ProcessingInstruction}
  alias Formata.XML.XSLT.Compiler
  import Formata.XML.XSLT, only: [fail: 2, fail: 3]

  @void ~w(area base basefont br col frame hr img input isindex link meta param embed source track wbr)
  @blocks ~w(address article aside blockquote body caption colgroup dd div dl dt fieldset figcaption
             figure footer form h1 h2 h3 h4 h5 h6 head header hr li main nav ol p pre section table
             tbody td tfoot th thead tr ul)
  @boolean ~w(allowfullscreen async autofocus autoplay checked compact controls declare default defer
              disabled formnovalidate hidden inert ismap itemscope loop multiple muted nohref nomodule noresize
              noshade novalidate nowrap open playsinline readonly required reversed selected)
  @uris ~w(action archive background cite classid codebase data formaction href longdesc manifest poster
           profile src usemap)

  # The default is determined by the first result element. Top-level
  # comments, whitespace and processing instructions do not affect it.
  def method(items, output), do: output["method"] || default(items)

  defp default([%Element{name: %Name{uri: nil, local: tag}} | _]),
    do: if(String.downcase(tag, :ascii) == "html", do: "html", else: "xml")

  defp default([%Element{} | _]), do: "xml"

  defp default([s | rest]) when is_binary(s),
    do: if(Compiler.whitespace?(s), do: default(rest), else: "xml")

  defp default([_ | rest]), do: default(rest)
  defp default([]), do: "xml"

  def serialize(items, output, limits) do
    state = %{
      max: limits.max_output_bytes,
      size: 0,
      data: [],
      output: output,
      first: true,
      indent: output["indent"] == "yes"
    }

    result =
      case method(items, output) do
        "text" -> Enum.reduce(items, state, &text/2)
        "html" -> children(items, :text, state)
      end

    {:ok, result.data |> Enum.reverse() |> IO.iodata_to_binary()}
  catch
    {:xslt, error} -> {:error, [error]}
  end

  defp text(s, state) when is_binary(s), do: put(state, s)
  defp text(%Element{children: nodes}, state), do: Enum.reduce(nodes, state, &text/2)
  defp text(_, state), do: state

  defp children(nodes, mode, state),
    do: Enum.reduce(nodes, state, fn node, state -> html(node, mode, state) end)

  defp html(s, :raw, state) when is_binary(s), do: put(state, s)
  defp html(s, mode, state) when is_binary(s), do: escape(state, s, mode)
  defp html(%Comment{value: text}, _, state), do: put(state, ["<!--", text, "-->"])

  defp html(%ProcessingInstruction{target: target, data: data}, mode, state) do
    if mode != :xml and String.contains?(data, ">"),
      do: fail(:invalid_result, "HTML processing instruction contains a closing delimiter")

    put(state, [
      "<?",
      target,
      if(data == "", do: "", else: " "),
      data,
      if(mode == :xml, do: "?>", else: ">")
    ])
  end

  defp html(%Element{name: name} = el, _, state) do
    tag = if is_nil(name.uri), do: String.downcase(name.local, :ascii)
    qname = qualified(name)
    state = if state.first, do: doctype(%{state | first: false}), else: state
    state = put(state, ["<", qname])

    state =
      Enum.reduce(Enum.sort(el.namespaces), state, fn {prefix, uri}, state ->
        key = if prefix, do: ["xmlns:", prefix], else: "xmlns"
        attribute(state, key, uri, :xml_attr)
      end)

    state = Enum.reduce(el.attributes, state, &attr(&1, tag, &2))

    cond do
      tag in @void ->
        if el.children != [],
          do: fail(:invalid_result, "HTML void element cannot have children", %{name: tag})

        put(state, ">")

      is_nil(tag) and el.children == [] ->
        put(state, "/>")

      true ->
        mode =
          cond do
            is_nil(tag) -> :xml
            tag in ["script", "style"] -> :raw
            true -> :text
          end

        nodes =
          if tag == "head", do: Enum.reject(el.children, &encoding_meta?/1), else: el.children

        # Explicit indentation must not introduce spaces between inline
        # elements or change preformatted text, even inside nested tags.
        parent = state.indent

        indent =
          parent and tag not in [nil, "pre", "textarea", "script", "style"] and
            Formata.XML.attribute(el, {"http://www.w3.org/XML/1998/namespace", "space"}) !=
              "preserve"

        lines =
          indent and
            ((tag == "head" and not Enum.any?(nodes, &is_binary/1)) or
               (nodes != [] and Enum.all?(nodes, &block?/1)))

        state = put(%{state | indent: indent}, ">")
        state = if tag == "head", do: meta(line(state, lines)), else: state

        state =
          Enum.reduce(nodes, state, fn item, state -> html(item, mode, line(state, lines)) end)

        put(line(%{state | indent: parent}, lines), ["</", qname, ">"])
    end
  end

  defp line(state, true), do: put(state, "\n")
  defp line(state, false), do: state

  defp block?(%Element{name: %Name{uri: nil, local: name}}),
    do: String.downcase(name, :ascii) in @blocks

  defp block?(_), do: false

  defp qualified(%Name{prefix: nil, local: local}), do: local
  defp qualified(%Name{prefix: p, local: local}), do: [p, ":", local]

  defp attr(%Attribute{name: name, value: value}, tag, state) do
    key = qualified(name)
    local = if tag && is_nil(name.uri), do: String.downcase(name.local, :ascii)

    cond do
      is_nil(local) ->
        attribute(state, key, value, :xml_attr)

      local in @boolean ->
        put(state, [" ", key])

      local in @uris and (local != "data" or tag == "object") ->
        attribute(state, key, value, :uri)

      true ->
        attribute(state, key, value, :attr)
    end
  end

  defp attribute(state, key, value, mode) do
    state |> put([" ", key, "=\""]) |> escape(value, mode) |> put("\"")
  end

  defp meta(state) do
    state
    |> put(~s(<meta http-equiv="Content-Type" content="))
    |> escape(state.output["media-type"] || "text/html", :attr)
    |> put(~s(; charset=UTF-8">))
  end

  defp encoding_meta?(%Element{name: %Name{uri: nil, local: local}, attributes: attrs}) do
    String.downcase(local, :ascii) == "meta" and
      Enum.any?(attrs, fn a ->
        is_nil(a.name.uri) and
          case String.downcase(a.name.local, :ascii) do
            "http-equiv" -> String.downcase(a.value, :ascii) == "content-type"
            "charset" -> true
            _ -> false
          end
      end)
  end

  defp encoding_meta?(_), do: false

  defp doctype(%{output: output} = state) do
    public = output["doctype-public"]
    system = output["doctype-system"]

    cond do
      public && system ->
        put(state, ["<!DOCTYPE html PUBLIC ", quoted(public), " ", quoted(system), ">"])

      public ->
        put(state, ["<!DOCTYPE html PUBLIC ", quoted(public), ">"])

      system ->
        put(state, ["<!DOCTYPE html SYSTEM ", quoted(system), ">"])

      true ->
        state
    end
  end

  defp quoted(value) do
    cond do
      String.contains?(value, ["<", ">"]) ->
        fail(:invalid_result, "unsafe HTML doctype identifier")

      not String.contains?(value, "\"") ->
        ["\"", value, "\""]

      not String.contains?(value, "'") ->
        ["'", value, "'"]

      true ->
        fail(:invalid_result, "unquotable HTML doctype identifier")
    end
  end

  # Bound allocations even when a large value needs escaping at every
  # byte. Pass the next byte of the remaining input to preserve the HTML
  # attribute exception for &{ across a chunk boundary.
  defp escape(state, <<chunk::binary-size(4096), rest::binary>>, mode) do
    next = if rest != "", do: :binary.first(rest)
    state |> put(encode(chunk, mode, next, "")) |> escape(rest, mode)
  end

  defp escape(state, "", _), do: state
  defp escape(state, body, mode), do: put(state, encode(body, mode, nil, ""))

  defp encode("", _, _, acc), do: acc

  defp encode(<<c, rest::binary>>, mode, next, acc) do
    acc =
      cond do
        c == ?& and mode in [:attr, :uri] and
            (match?(<<"{", _::binary>>, rest) or (rest == "" and next == ?{)) ->
          <<acc::binary, c>>

        c == ?& ->
          <<acc::binary, "&amp;">>

        c == ?< and mode not in [:attr, :uri] ->
          <<acc::binary, "&lt;">>

        c == ?> and mode not in [:attr, :uri] ->
          <<acc::binary, "&gt;">>

        c == ?" and mode in [:attr, :uri, :xml_attr] ->
          <<acc::binary, "&quot;">>

        c == ?\r and mode in [:xml, :xml_attr] ->
          <<acc::binary, "&#xD;">>

        c == ?\n and mode == :xml_attr ->
          <<acc::binary, "&#xA;">>

        c == ?\t and mode == :xml_attr ->
          <<acc::binary, "&#x9;">>

        mode == :uri and (c <= 32 or c >= 127) ->
          <<acc::binary, ?%, hex(div(c, 16)), hex(rem(c, 16))>>

        true ->
          <<acc::binary, c>>
      end

    encode(rest, mode, next, acc)
  end

  defp hex(n) when n < 10, do: ?0 + n
  defp hex(n), do: ?A + n - 10

  defp put(state, item) do
    n = state.size + IO.iodata_length(item)

    if n > state.max,
      do:
        fail(:limit_exceeded, "XSLT max_output_bytes exceeded", %{
          limit: :max_output_bytes,
          max: state.max,
          actual: n
        })

    %{state | data: [item | state.data], size: n}
  end
end
