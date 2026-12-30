defmodule Formata.XML.XSLT.FunctionsTest do
  use ExUnit.Case, async: true
  alias Formata.XML.{XPath, XSLT}

  @xsl "http://www.w3.org/1999/XSL/Transform"
  @names ~w(system-property function-available element-available unparsed-entity-uri)

  defp sheet(select, default \\ @xsl) do
    """
    <xsl:stylesheet xmlns:xsl="#{@xsl}" version="1.0" xmlns:ext="urn:ext">
      <xsl:output method="text"/>
      <xsl:template match="/">
        <xsl:value-of xmlns:a="#{@xsl}" xmlns="#{default}" select="#{select}"/>
      </xsl:template>
    </xsl:stylesheet>
    """
  end

  test "processor properties use the instruction scope, expose a numeric version and no environment" do
    for {key, value} <- [
          {"a:version", "1"},
          {"xsl:vendor", "Formata"},
          {"a:vendor-url", "https://github.com/gsmlg-dev/formata"},
          {"ext:vendor", ""},
          {"HOME", ""},
          {"version", ""},
          {"xsl:unknown", ""}
        ] do
      assert {:ok, ^value} = XSLT.transform("<r/>", sheet("system-property('#{key}')"))
    end

    assert {:ok, "true"} =
             XSLT.transform(
               ~s(<r xmlns:a="urn:other" name="a:version"/>),
               sheet("system-property(r/@name) = '1.0'")
             )
  end

  test "availability distinguishes functions, instructions and declarations" do
    for name <- ~w(current key generate-id format-number translate concat id) ++ @names do
      assert {:ok, "true"} = XSLT.transform("<r/>", sheet("function-available('#{name}')"))
    end

    for name <- ~w(ext:id xsl:current document nonexistent text) do
      assert {:ok, "false"} = XSLT.transform("<r/>", sheet("function-available('#{name}')"))
    end

    for name <- ~w(xsl:if a:apply-imports xsl:variable xsl:fallback a:message xsl:copy-of) do
      assert {:ok, "true"} = XSLT.transform("<r/>", sheet("element-available('#{name}')"))
    end

    for name <- ~w(xsl:template xsl:param xsl:key xsl:sort a:when ext:if a:unknown) do
      assert {:ok, "false"} = XSLT.transform("<r/>", sheet("element-available('#{name}')"))
    end
  end

  test "only element availability expands unprefixed QNames with the default namespace" do
    select = "concat(element-available('value-of'), '|', function-available('key'))"
    assert {:ok, "true|true"} = XSLT.transform("<r/>", sheet(select))

    for default <- ["", "urn:extension"] do
      assert {:ok, "false|true"} = XSLT.transform("<r/>", sheet(select, default))
    end
  end

  test "unparsed entities have no URI and DTD loading remains disabled" do
    assert {:ok, ""} = XSLT.transform("<r/>", sheet("unparsed-entity-uri('a:b')"))

    assert {:error, [%{code: :doctype}]} =
             XSLT.transform("<!DOCTYPE r><r/>", sheet("unparsed-entity-uri('logo')"))

    assert {:error, [%{code: :limit_exceeded}]} =
             XSLT.transform("<r/>", sheet("unparsed-entity-uri('logo')"), max_string_bytes: 3)

    assert {:error, [%{code: :limit_exceeded}]} =
             XSLT.transform("<r/>", sheet("system-property('a:vendor-url')"),
               max_string_bytes: 16
             )
  end

  test "function arities are checked only in the XSLT dialect and QNames at evaluation" do
    for name <- @names do
      assert {:error, [%{code: :unsupported_function}]} = XPath.compile("#{name}('x')")
      assert {:error, [%{code: :invalid_arity}]} = XSLT.compile(sheet("#{name}()"))
      assert {:error, [%{code: :invalid_arity}]} = XSLT.compile(sheet("#{name}('x','y')"))
    end

    for name <- ~w(system-property function-available element-available) do
      assert {:error, [%{code: :invalid_name}]} = XSLT.transform("<r/>", sheet("#{name}('@@')"))

      assert {:error, [%{code: :unbound_prefix}]} =
               XSLT.transform("<r/>", sheet("#{name}('no:prefix')"))
    end
  end
end
