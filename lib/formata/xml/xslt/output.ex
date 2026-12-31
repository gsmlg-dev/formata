defmodule Formata.XML.XSLT.Output do
  @moduledoc false

  alias Formata.XML.{Attribute, Comment, Element, Name, ProcessingInstruction}
  alias Formata.XML.XSLT.{Compiler, Encoding, HTMLEntities}
  import Formata.XML.XSLT, only: [fail: 2, fail: 3]

  @void ~w(area base basefont br col frame hr img input isindex link meta param embed source track wbr)
  @blocks ~w(address article aside blockquote body caption colgroup dd div dl dt fieldset figcaption
             figure footer form h1 h2 h3 h4 h5 h6 head header hr li main nav ol p pre section table
             tbody td tfoot th thead tr ul)
  # Consecutive inline siblings stay together even when indentation is
  # requested. Table cells are adjacent in the Xalan HTML layout.
  @inline ~w(a abbr acronym applet b basefont bdo big button cite code del dfn em font i iframe
             img input ins kbd label map object q s samp select small span strike strong sub sup
             td textarea th tt u var)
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

  defp default([{:raw, text} | rest]), do: default([text | rest])
  defp default([_ | rest]), do: default(rest)
  defp default([]), do: "xml"

  def serialize(items, output, limits) do
    xalan = limits.compatibility == :xalan

    state = %{
      xalan: xalan,
      max_char: Encoding.repertoire(output) || 0x10FFFF,
      max: limits.max_output_bytes,
      size: 0,
      data: [],
      output: output,
      first: true,
      indent: output["indent"] == "yes" or (xalan and is_nil(output["indent"]))
    }

    result =
      case method(items, output) do
        "text" -> Enum.reduce(items, state, &text/2)
        "html" -> html_output(items, state)
      end

    {:ok, result.data |> Enum.reverse() |> IO.iodata_to_binary()}
  catch
    {:xslt, error} -> {:error, [error]}
  end

  defp text(s, state) when is_binary(s), do: put(state, s)
  defp text({:raw, s}, state), do: put(state, s)
  defp text(%Element{children: nodes}, state), do: Enum.reduce(nodes, state, &text/2)
  defp text(_, state), do: state

  # Xalan emits the declaration ahead of any top-level PIs and terminates
  # the last tag with a line break unless the stylesheet opts out.
  defp html_output(items, %{xalan: true} = state) do
    state =
      if Enum.any?(items, &is_struct(&1, Element)),
        do: doctype(%{state | first: false}),
        else: state

    state =
      Enum.reduce(items, state, fn node, state ->
        line(html(node, :text, state), is_struct(node, ProcessingInstruction))
      end)

    line(state, state.indent and is_struct(List.last(items), Element))
  end

  defp html_output(items, state), do: Enum.reduce(items, state, &html(&1, :text, &2))

  defp html({:raw, text}, _, state), do: put(state, text)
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

        # Preserve text inside preformatted and inline elements. Restore
        # the parent setting when returning from a nested element.
        indent =
          state.indent and tag not in ["pre", "textarea", "script", "style"] and
            if(state.xalan, do: tag not in @inline, else: tag != nil) and
            Formata.XML.attribute(el, {"http://www.w3.org/XML/1998/namespace", "space"}) !=
              "preserve"

        body = contents(nodes, mode, tag, put(%{state | indent: indent}, ">"))
        put(%{body | indent: state.indent}, ["</", qname, ">"])
    end
  end

  defp contents(nodes, mode, tag, %{xalan: true, indent: true} = state) do
    state = if tag == "head", do: meta(line(state, true)), else: state

    {state, last} =
      Enum.reduce(nodes, {state, :start}, fn node, {state, prev} ->
        kind = layout(node)

        newline =
          (kind == :block and prev != :text) or
            (kind == :inline and prev in [:start, :block])

        {html(node, mode, line(state, newline)), kind}
      end)

    line(state, last != :text and (last != :start or tag == "head"))
  end

  defp contents(nodes, mode, tag, state) do
    lines =
      state.indent and
        ((tag == "head" and not Enum.any?(nodes, &(layout(&1) == :text))) or
           (nodes != [] and Enum.all?(nodes, &block?/1)))

    state = if tag == "head", do: meta(line(state, lines)), else: state
    state = Enum.reduce(nodes, state, fn item, state -> html(item, mode, line(state, lines)) end)
    line(state, lines)
  end

  defp layout(%Element{name: %Name{uri: nil, local: local}}) do
    if String.downcase(local, :ascii) in @inline, do: :inline, else: :block
  end

  defp layout(%Element{}), do: :block
  defp layout({:raw, _}), do: :text
  defp layout(s) when is_binary(s), do: :text
  defp layout(_), do: :misc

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

      local in @boolean and
          (not state.xalan or value == "" or String.downcase(value, :ascii) == local) ->
        put(state, [" ", key])

      local in @uris and (local != "data" or tag == "object") ->
        attribute(state, key, value, if(state.xalan, do: :xalan_uri, else: :uri))

      true ->
        attribute(state, key, value, :attr)
    end
  end

  defp attribute(state, key, value, mode) do
    state |> put([" ", key, "=\""]) |> escape(value, mode) |> put("\"")
  end

  defp meta(state) do
    name = if state.xalan, do: "META", else: "meta"
    encoding = state.output["encoding"] || "UTF-8"

    state
    |> put(["<", name, ~s( http-equiv="Content-Type" content=")])
    |> escape(state.output["media-type"] || "text/html", :attr)
    |> put(["; charset=", encoding, "\">"])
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

    name = if state.xalan, do: "HTML", else: "html"

    if public || system do
      id =
        cond do
          public && system -> [" PUBLIC ", quoted(public), " ", quoted(system)]
          public -> [" PUBLIC ", quoted(public)]
          system -> [" SYSTEM ", quoted(system)]
        end

      state |> put(["<!DOCTYPE ", name, id, ">"]) |> line(state.xalan)
    else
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

  # Flush a bounded buffer between characters. Keep the next byte of
  # input visible for the HTML attribute exception for &{. URI escaping
  # always operates on UTF-8 bytes, independent of the result encoding.
  defp escape(state, body, mode), do: encode(body, mode, state, "")

  defp encode("", _, state, ""), do: state
  defp encode("", _, state, acc), do: put(state, acc)

  defp encode(input, mode, state, acc) when byte_size(acc) >= 4096,
    do: encode(input, mode, put(state, acc), "")

  defp encode(<<c::utf8, rest::binary>>, mode, state, acc)
       when c > 127 and mode not in [:uri, :xalan_uri] do
    entity = if state.xalan and mode in [:attr, :text], do: HTMLEntities.get(c)

    acc =
      cond do
        entity -> <<acc::binary, ?&, entity::binary, ?;>>
        c > state.max_char -> <<acc::binary, "&#", Integer.to_string(c)::binary, ?;>>
        true -> <<acc::binary, c::utf8>>
      end

    encode(rest, mode, state, acc)
  end

  defp encode(<<c, rest::binary>>, mode, state, acc) do
    acc =
      cond do
        c == ?& and mode in [:attr, :uri] and
            match?(<<"{", _::binary>>, rest) ->
          <<acc::binary, c>>

        c == ?& ->
          <<acc::binary, "&amp;">>

        c == ?< and mode not in [:attr, :uri, :xalan_uri] ->
          <<acc::binary, "&lt;">>

        c == ?> and mode not in [:attr, :uri, :xalan_uri] ->
          <<acc::binary, "&gt;">>

        c == ?" and mode in [:attr, :uri, :xml_attr] ->
          <<acc::binary, "&quot;">>

        c == ?\r and mode in [:xml, :xml_attr] ->
          <<acc::binary, "&#xD;">>

        c == ?\n and mode == :xml_attr ->
          <<acc::binary, "&#xA;">>

        c == ?\t and mode == :xml_attr ->
          <<acc::binary, "&#x9;">>

        (mode == :uri and (c <= 32 or c >= 127)) or
            (mode == :xalan_uri and (c < 32 or c == ?" or c >= 127)) ->
          <<acc::binary, ?%, hex(div(c, 16)), hex(rem(c, 16))>>

        true ->
          <<acc::binary, c>>
      end

    encode(rest, mode, state, acc)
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
