defmodule Formata.XML.XSLT.Stylesheet do
  @moduledoc false
  alias Formata.XML
  alias Formata.XML.{Element, Namespaces, Resource}
  alias Formata.XML.XSLT.Compiler
  import Formata.XML.XSLT, only: [fail: 2]

  @xsl "http://www.w3.org/1999/XSL/Transform"
  @xml "http://www.w3.org/XML/1998/namespace"
  @roots ~w(stylesheet transform)
  @declarations ~w(import include template output key strip-space preserve-space attribute-set
                   decimal-format namespace-alias variable param)
  @instructions ~w(apply-templates apply-imports call-template element attribute text
                  processing-instruction comment copy value-of number for-each if choose
                  variable copy-of message fallback sort with-param param when otherwise)
  @literal_attrs ~w(version exclude-result-prefixes extension-element-prefixes use-attribute-sets)

  # Every imported or included document starts with a fresh set of bindings,
  # extension designations and processing mode, even at the same import rank.
  def module(root, uri, compatibility) do
    ctx = %{
      scope: Namespaces.initial(),
      origin: {uri, uri},
      compatibility: compatibility,
      preserve: false,
      excluded: MapSet.new([@xsl, @xml]),
      extensions: MapSet.new(),
      output_ns: %{},
      forward: false
    }

    case root.name do
      %{uri: @xsl, local: tag} when tag in @roots ->
        sheet = read(root, ctx, :sheet)
        unless sheet.attrs["version"], do: invalid("missing version on xsl:#{tag}")

        unless sheet.forward or
                 Map.keys(sheet.attrs) --
                   ~w(id version exclude-result-prefixes extension-element-prefixes) == [],
               do: unsupported("unsupported stylesheet attribute")

        if Enum.any?(sheet.children, &is_binary/1), do: invalid("unexpected top-level text")
        sheet.children

      %{uri: @xsl} ->
        invalid("expected xsl:stylesheet or xsl:transform")

      _ ->
        unless XML.attribute(root, {@xsl, "version"}),
          do: invalid("missing xsl:version on literal stylesheet")

        literal = read(root, ctx, :template)

        [
          %{
            tag: "template",
            attrs: %{"match" => "/"},
            scope: literal.scope,
            origin: literal.origin,
            children: [literal],
            forward: false
          }
        ]
    end
  end

  defp read(%Element{} = el, ctx, level) do
    scope = Map.merge(ctx.scope, el.namespaces)
    scope = if scope[nil] == "", do: Map.delete(scope, nil), else: scope
    tag = if el.name.uri == @xsl, do: el.name.local, else: :literal

    # The module identifies document('') even where xml:base changes the
    # base URI for relative references in an expression or directive.
    {module, base} = ctx.origin

    origin =
      case XML.attribute(el, {@xml, "base"}) do
        nil ->
          ctx.origin

        "" ->
          ctx.origin

        ref ->
          # Braces on a literal result element denote an attribute value
          # template. Its result cannot change an expression's static base.
          if tag == :literal and String.contains?(ref, ["{", "}"]),
            do: ctx.origin,
            else: {module, Resource.resolve(base, ref)}
      end

    preserve =
      case XML.attribute(el, {@xml, "space"}) do
        "preserve" -> true
        "default" -> false
        nil -> ctx.preserve
        _ -> invalid("invalid xml:space")
      end

    version = control(el, tag, "version")
    forward = if version, do: forward?(version), else: ctx.forward
    extensions = prefixes(control(el, tag, "extension-element-prefixes"), ctx.extensions, scope)
    excluded = prefixes(control(el, tag, "exclude-result-prefixes"), ctx.excluded, scope)

    excluded =
      if extensions == ctx.extensions, do: excluded, else: MapSet.union(excluded, extensions)

    output_ns =
      if map_size(el.namespaces) == 0 and excluded == ctx.excluded do
        ctx.output_ns
      else
        Map.reject(scope, fn {_, uri} -> MapSet.member?(excluded, uri) end)
      end

    ctx = %{
      ctx
      | scope: scope,
        origin: origin,
        preserve: preserve,
        excluded: excluded,
        extensions: extensions,
        output_ns: output_ns,
        forward: forward
    }

    cond do
      level == :template and
          ((tag == :literal and MapSet.member?(extensions, el.name.uri)) or
             (tag != :literal and forward and tag not in @instructions)) ->
        # Unknown instructions are inert until selected. Only the direct
        # fallback children are part of the executable program.
        fallbacks =
          for %Element{name: %{uri: @xsl, local: "fallback"}} = child <- el.children,
              do: read(child, ctx, :fallback)

        %{tag: :unavailable, name: el.name, scope: scope, origin: origin, children: fallbacks}

      tag == :literal ->
        literal(el, ctx)

      true ->
        if not forward and Enum.any?(el.attributes, &(&1.name.uri == @xsl)),
          do: unsupported("XSLT attributes on xsl:#{tag} must be unqualified")

        attrs =
          for %{name: %{uri: nil, local: k}, value: v} <- el.attributes, into: %{}, do: {k, v}

        children =
          if tag == "fallback" and level != :fallback, do: [], else: children(el, tag, ctx)

        %{
          tag: tag,
          scope: scope,
          origin: origin,
          children: children,
          attrs: attrs,
          forward: forward
        }
    end
  end

  defp children(el, tag, ctx) do
    top = tag in @roots

    # Comments never separate text nodes. Xalan treats a processing
    # instruction as a boundary when stripping stylesheet whitespace.
    el.children
    |> Enum.reject(
      &(is_struct(&1, Formata.XML.Comment) or
          (ctx.compatibility != :xalan and is_struct(&1, Formata.XML.ProcessingInstruction)))
    )
    |> Compiler.coalesce()
    |> Enum.flat_map(fn
      %Element{name: %{uri: uri, local: local}} = child ->
        cond do
          top and uri != nil and uri != @xsl -> []
          top and ctx.forward and (uri != @xsl or local not in @declarations) -> []
          top and is_nil(uri) -> invalid("top-level data must have a namespace")
          top -> [read(child, ctx, :declaration)]
          true -> [read(child, ctx, :template)]
        end

      s when is_binary(s) ->
        if tag == "text" or ctx.preserve or not Compiler.whitespace?(s), do: [s], else: []

      _ ->
        []
    end)
  end

  defp literal(el, ctx) do
    literal =
      Enum.flat_map(el.attributes, fn a ->
        cond do
          a.name.uri != @xsl -> [{a.name, a.value}]
          a.name.local in @literal_attrs or ctx.forward or ctx.compatibility == :xalan -> []
          true -> unsupported("unsupported xsl:#{a.name.local} on literal element")
        end
      end)

    %{
      tag: :literal,
      scope: ctx.scope,
      origin: ctx.origin,
      children: children(el, :literal, ctx),
      literal: literal,
      uses: XML.attribute(el, {@xsl, "use-attribute-sets"}),
      name: el.name,
      ns: if(el.namespaces[nil] == "", do: Map.put(ctx.output_ns, nil, ""), else: ctx.output_ns)
    }
  end

  defp control(el, :literal, attr), do: XML.attribute(el, {@xsl, attr})
  defp control(el, tag, attr) when tag in @roots, do: XML.attribute(el, attr)
  defp control(_, _, _), do: nil

  defp prefixes(nil, set, _), do: set

  defp prefixes(value, set, scope) do
    value
    |> String.split([" ", "\t", "\r", "\n"], trim: true)
    |> Enum.reduce(set, fn p, acc ->
      uri = scope[if(p != "#default", do: p)] || invalid("unbound namespace prefix #{p}")
      MapSet.put(acc, uri)
    end)
  end

  defp forward?(version) do
    unless Regex.match?(~r/\A(?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+)\z/, version),
      do: invalid("expected a numeric XSLT version")

    not Regex.match?(~r/\A0*1(?:\.0*)?\z/, version)
  end

  defp invalid(message), do: fail(:invalid_stylesheet, message)
  defp unsupported(message), do: fail(:unsupported_feature, message)
end
