defmodule Formata.XML.DTD.Parser do
  @moduledoc false

  import Formata.XML.DTD.Tokens

  alias Formata.XML.DTD.{AST, ContentModel, Tokens}
  alias Formata.XML.DTD.AST.{Attribute, Element, Entity}
  alias Formata.XML.{References, Syntax}

  @types %{
    "CDATA" => :cdata,
    "ID" => :id,
    "IDREF" => :idref,
    "IDREFS" => :idrefs,
    "ENTITY" => :entity,
    "ENTITIES" => :entities,
    "NMTOKEN" => :nmtoken,
    "NMTOKENS" => :nmtokens
  }

  # The XML parser has framed the token and checked its UTF-8 and XML
  # characters. Keep raw values and offsets for subsequent entity handling.
  @spec parse(binary(), map()) ::
          {:ok, AST.t()} | {:error, atom(), binary(), non_neg_integer(), map()}
  def parse(raw, limits) do
    state = %{size: byte_size(raw), limits: limits, declarations: [], count: 0}
    {:ok, doctype(raw, state)}
  catch
    {Tokens, code, message, left, details} ->
      {:error, code, message, byte_size(raw) - left, details}
  end

  defp doctype("<!DOCTYPE" <> input, state) do
    {name, tail} = qname(space(input))

    case skip(tail) do
      ">" -> %AST{name: name}
      "[" <> rest -> %AST{name: name, declarations: subset(skip(rest), state)}
      "SYSTEM" <> _ = rest -> external(rest)
      "PUBLIC" <> _ = rest -> external(rest)
      rest -> syntax(rest, "expected an internal subset or the end of DOCTYPE")
    end
  end

  defp doctype(input, _), do: syntax(input, "expected <!DOCTYPE")

  defp subset("]" <> tail, state) do
    case skip(tail) do
      ">" -> Enum.reverse(state.declarations)
      other -> syntax(other, "expected > after the DTD internal subset")
    end
  end

  defp subset("<!--" <> rest, state) do
    tail = after_delimiter(rest, "--")
    subset(skip(finish(tail)), state)
  end

  defp subset("<?" <> rest, state) do
    {target, tail} = ncname(rest)

    if byte_size(target) == 3 and String.downcase(target, :ascii) == "xml",
      do: syntax(rest, "invalid XML processing instruction target")

    tail =
      case tail do
        "?>" <> next -> next
        other -> after_delimiter(space(other), "?>")
      end

    subset(skip(tail), state)
  end

  defp subset("<!ELEMENT" <> rest = input, state) do
    count_declaration(input, state)
    {name, tail} = qname(space(rest))
    {model, tail} = ContentModel.parse(space(tail), state.limits.max_dtd_depth)
    element = %Element{name: name, model: model, offset: offset(state, input)}
    subset(skip(finish(skip(tail))), add(state, element))
  end

  defp subset("<!ENTITY" <> rest = input, state) do
    count_declaration(input, state)
    input_name = space(rest)

    if match?(<<?%, c, _::binary>> when c in [9, 10, 13, 32], input_name),
      do: parameter_entity(input_name)

    {name, tail} = ncname(input_name)
    {value, pos, tail} = entity_value(space(tail), state)
    entity = %Entity{name: name, value: value, offset: offset(state, input), value_offset: pos}
    subset(skip(finish(skip(tail))), add(state, entity))
  end

  defp subset("<!ATTLIST" <> rest, state) do
    {element, tail} = qname(space(rest))
    attributes(tail, element, state)
  end

  defp subset("<!NOTATION" <> _ = rest, _),
    do: fail(rest, :unsupported_dtd, "notation declarations are unsupported")

  defp subset("<![" <> tail = rest, _) do
    case Syntax.take_name(skip(tail)) do
      {keyword, _} when keyword in ["IGNORE", "INCLUDE"] ->
        fail(rest, :unsupported_dtd, "conditional sections are unsupported")

      _ ->
        syntax(rest, "unexpected section inside the DTD internal subset")
    end
  end

  defp subset(input, _), do: syntax(input, "expected a DTD declaration or ]")

  defp after_delimiter(input, delimiter) do
    case :binary.match(input, delimiter) do
      {i, size} -> binary_part(input, i + size, byte_size(input) - i - size)
      :nomatch -> syntax(input, "unterminated DTD comment or processing instruction")
    end
  end

  defp finish(">" <> rest), do: rest
  defp finish(input), do: syntax(input, "expected > at the end of a declaration")

  defp entity_value("SYSTEM" <> _ = input, _), do: external(input)
  defp entity_value("PUBLIC" <> _ = input, _), do: external(input)
  defp entity_value(input, state), do: quoted(input, :entity, state)

  defp external(input),
    do: fail(input, :external_entity, "external DTD subsets and entities are disabled")

  defp attributes(input, element, state) do
    case skip(input) do
      ">" <> rest ->
        subset(skip(rest), state)

      ^input ->
        syntax(input, "expected whitespace before an attribute definition")

      rest ->
        count_declaration(rest, state)
        {name, tail} = qname(rest)
        {type, tail} = attribute_type(space(tail))
        {default, pos, tail} = default(space(tail), state)

        attribute = %Attribute{
          element: element,
          name: name,
          type: type,
          default: default,
          offset: offset(state, rest),
          value_offset: pos
        }

        attributes(tail, element, add(state, attribute))
    end
  end

  defp attribute_type("(" <> rest), do: enumeration(skip(rest), :enumeration, [])

  defp attribute_type("NOTATION" <> rest) do
    case space(rest) do
      "(" <> tail -> enumeration(skip(tail), :notation, [])
      input -> syntax(input, "expected ( for a NOTATION attribute")
    end
  end

  defp attribute_type(input) do
    {name, rest} = Syntax.take_name(input)

    case Map.fetch(@types, name) do
      {:ok, type} -> {type, rest}
      :error -> syntax(input, "unknown XML attribute type")
    end
  end

  defp enumeration(input, type, values) do
    {value, rest} = if type == :notation, do: ncname(input), else: nmtoken(input)

    case skip(rest) do
      "|" <> tail -> enumeration(skip(tail), type, [value | values])
      ")" <> tail -> {{type, Enum.reverse([value | values])}, tail}
      other -> syntax(other, "expected | or ) in attribute enumeration")
    end
  end

  defp default("#REQUIRED" <> rest, _), do: {:required, nil, rest}
  defp default("#IMPLIED" <> rest, _), do: {:implied, nil, rest}
  defp default("#FIXED" <> rest, state), do: literal(space(rest), :fixed, state)
  defp default(input, state), do: literal(input, :value, state)

  defp literal(input, kind, state) do
    {value, offset, rest} = quoted(input, :attribute, state)
    {{kind, value}, offset, rest}
  end

  defp quoted(<<quote, rest::binary>>, kind, state) when quote in [?', ?"] do
    tail = scan_value(rest, quote, kind)
    size = byte_size(rest) - byte_size(tail) - 1
    value = :binary.copy(binary_part(rest, 0, size))
    {value, offset(state, rest), tail}
  end

  defp quoted(input, _, _), do: syntax(input, "expected a quoted DTD value")

  defp scan_value(<<q, tail::binary>>, q, _), do: tail

  defp scan_value("%" <> _ = input, _, :entity),
    do: syntax(input, "literal % in an XML entity value")

  defp scan_value("<" <> _ = input, _, :attribute),
    do: syntax(input, "literal < in an XML attribute default")

  defp scan_value("&#" <> _ = input, q, kind) do
    <<"&", digits::binary>> = input

    case References.reference(digits) do
      {_, rest} -> scan_value(rest, q, kind)
      {:error, code, message} -> fail(input, code, message)
    end
  end

  defp scan_value("&" <> rest = input, q, kind) do
    {name, tail} = Syntax.take_name(rest)

    case tail do
      ";" <> next ->
        if not Syntax.valid_ncname?(name), do: invalid_reference(input)
        scan_value(next, q, kind)

      _ ->
        invalid_reference(input)
    end
  end

  defp scan_value(<<_, tail::binary>>, q, kind), do: scan_value(tail, q, kind)
  defp scan_value("", _, _), do: syntax("", "unterminated DTD value")

  defp invalid_reference(input), do: fail(input, :invalid_reference, "invalid XML reference")

  defp offset(state, input), do: state.size - byte_size(input)

  defp count_declaration(input, state),
    do:
      check_limit(
        input,
        :max_dtd_declarations,
        state.limits.max_dtd_declarations,
        state.count + 1
      )

  defp add(state, declaration),
    do: %{state | declarations: [declaration | state.declarations], count: state.count + 1}
end
