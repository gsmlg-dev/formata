defmodule Formata.MixProject do
  use Mix.Project

  @version "0.24.0"
  @source_url "https://github.com/gsmlg-dev/formata"

  def project do
    [
      app: :formata,
      version: @version,
      elixir: "~> 1.18",
      start_permanent: Mix.env() == :prod,
      elixirc_paths: elixirc_paths(Mix.env()),
      deps: deps(),
      description: "Composable data codecs, schemas, and validation for Elixir.",
      package: package(),
      docs: docs(),
      source_url: @source_url
    ]
  end

  def application do
    [extra_applications: [:logger]]
  end

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  # Forked modules under lib/formata/ and src/ keep Formata free of runtime
  # dependencies (see NOTICE.md).
  defp deps do
    [
      {:ex_doc, "~> 0.40", only: :dev, runtime: false}
    ]
  end

  defp package do
    [
      licenses: ["MIT", "Apache-2.0", "BSD-2-Clause", "Unicode-3.0"],
      links: %{
        "GitHub" => @source_url,
        "Changelog" => "#{@source_url}/blob/main/CHANGELOG.md"
      },
      files:
        ~w(lib src include mix.exs README.md CHANGELOG.md LICENSE LICENSES NOTICE.md .formatter.exs docs)
    ]
  end

  defp docs do
    [
      main: "readme",
      source_ref: "v#{@version}",
      extras: [
        "README.md",
        "docs/design.md",
        "docs/xsd-conformance.md",
        "docs/xpath.md",
        "docs/xslt.md",
        "docs/xml-streaming.md",
        "docs/xml-dtd.md",
        "docs/xml-inference.md",
        "docs/xml-stability.md",
        "docs/toml-correctness-review.md",
        "docs/yaml-correctness-review.md",
        "docs/release.md",
        "CHANGELOG.md",
        "NOTICE.md",
        "LICENSE"
      ],
      groups_for_modules: [
        Codecs: [
          Formata.Codec,
          Formata.Codec.JSON,
          Formata.Codec.JSON.Stream,
          Formata.Codec.JSON5,
          Formata.Codec.TOML,
          Formata.Codec.YAML,
          Formata.Codec.XML
        ],
        XML: [
          Formata.XML,
          Formata.XML.Stream,
          Formata.XML.DTD,
          Formata.XML.DTD.AST,
          Formata.XML.DTD.AST.Entity,
          Formata.XML.DTD.AST.Attribute,
          Formata.XML.DTD.AST.Element,
          Formata.XML.Query,
          Formata.XML.XPath,
          Formata.XML.XPath.Context,
          Formata.XML.XPath.Namespace,
          Formata.XML.XSLT,
          Formata.XML.C14N,
          Formata.XML.Mapping,
          Formata.XML.Document,
          Formata.XML.Element,
          Formata.XML.Name,
          Formata.XML.Attribute,
          Formata.XML.Declaration,
          Formata.XML.Comment,
          Formata.XML.CDATA,
          Formata.XML.ProcessingInstruction
        ],
        Schemas: [
          Formata.Schema,
          Formata.Schema.Native,
          Formata.Schema.JSONSchema,
          Formata.Schema.XMLSchema,
          Formata.Schema.XMLInference,
          Formata.NativeSchema,
          Formata.NativeSchema.Error,
          Formata.NativeSchema.Walker
        ],
        Support: [
          Formata.JSON,
          Formata.JSON.OrderedObject,
          Formata.ImageInfo,
          Formata.Transform,
          Formata.Error
        ]
      ],
      filter_modules: &public_module?/2,
      skip_code_autolink_to: &internal_reference?/1
    ]
  end

  # Mentions of internal fork modules stay plain code text in the docs.
  @internal_ref ~r/^(?:[tc]:)?Formata\.(?:JSON\.Backend\b|ImageInfo\.[A-Z]|TOML\b|YAML\b|JSONPointer\b|JSONSchema\b|NativeSchema\.(?!(?:Error|Walker)\b)[A-Z])/
  defp internal_reference?(term), do: Regex.match?(@internal_ref, term)

  # Expose the native schema vocabulary and the image inspection API.
  @internal ~w(TOML YAML JSONPointer JSONSchema NativeSchema)
  defp public_module?(module, _metadata) do
    case Module.split(module) do
      ["Formata", "NativeSchema"] -> true
      ["Formata", "NativeSchema", "Error"] -> true
      ["Formata", "NativeSchema", "Walker"] -> true
      ["Formata", "JSON", "Backend" | _] -> false
      ["Formata", "ImageInfo", _ | _] -> false
      ["Formata", name | _] -> name not in @internal
      _ -> true
    end
  end
end
