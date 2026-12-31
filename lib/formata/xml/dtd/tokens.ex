defmodule Formata.XML.DTD.Tokens do
  @moduledoc false

  alias Formata.XML.Syntax

  # Keep suffixes of the original token until the AST or an error is built.
  # Copy just the names stored in the AST to avoid pinning the input document.
  def skip(<<c, tail::binary>>) when c in [9, 10, 13, 32], do: skip(tail)
  def skip(input), do: input

  def space(input) do
    case skip(input) do
      ^input -> syntax(input, "expected XML whitespace")
      tail -> tail
    end
  end

  def qname(input) do
    {name, rest} = Syntax.take_name(input)

    if Enum.all?(:binary.split(name, ":"), &Syntax.valid_ncname?/1),
      do: {:binary.copy(name), rest},
      else: syntax(input, "expected a qualified XML name")
  end

  def ncname(input) do
    {name, rest} = Syntax.take_name(input)

    if Syntax.valid_ncname?(name),
      do: {:binary.copy(name), rest},
      else: syntax(input, "expected an unprefixed XML name")
  end

  # Enumeration tokens can start with any NameChar. Prefix a valid
  # NameStartChar to reuse the XML 1.0 Fifth Edition character ranges.
  def nmtoken(input) do
    case :binary.match(input, [" ", "\r", "\n", "\t", "|", ")"]) do
      {size, 1} when size > 0 ->
        <<token::binary-size(^size), rest::binary>> = input
        if not Syntax.valid_name?("_" <> token), do: syntax(input, "invalid XML Nmtoken")
        {:binary.copy(token), rest}

      _ ->
        syntax(input, "expected an XML enumeration token")
    end
  end

  def check_limit(rest, key, max, actual) when actual > max do
    fail(rest, :limit_exceeded, "XML #{key} exceeded", %{limit: key, max: max, actual: actual})
  end

  def check_limit(_, _, _, _), do: :ok

  def syntax("%" <> tail = rest, message) do
    case Syntax.take_ncname(tail) do
      {name, ";" <> _} when name != "" -> parameter_entity(rest)
      _ -> fail(rest, :syntax, message)
    end
  end

  def syntax(rest, message), do: fail(rest, :syntax, message)

  def parameter_entity(rest),
    do: fail(rest, :unsupported_dtd, "parameter entities are unsupported")

  def fail(rest, code, message, details \\ %{}),
    do: throw({__MODULE__, code, message, byte_size(rest), details})
end
