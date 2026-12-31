defmodule Formata.XML.Name do
  @moduledoc """
  A resolved XML name. Compare `{uri, local}` for identity. The lexical prefix
  is retained for serialization. An absent URI or prefix is represented by `nil`.
  """
  @enforce_keys [:local]
  defstruct [:local, :prefix, :uri]
  @type t :: %__MODULE__{local: String.t(), prefix: String.t() | nil, uri: String.t() | nil}
end

defmodule Formata.XML.Attribute do
  @moduledoc "An XML attribute with its resolved name and normalized string value."
  @enforce_keys [:name, :value]
  defstruct [:name, :value]
  @type t :: %__MODULE__{name: Formata.XML.Name.t(), value: String.t()}
end

defmodule Formata.XML.Declaration do
  @moduledoc """
  The optional XML declaration. Decoding normalizes an explicit encoding
  to `"UTF-8"`. Absent encoding and standalone fields are `nil`.
  """
  defstruct version: "1.0", encoding: nil, standalone: nil

  @type t :: %__MODULE__{
          version: String.t(),
          encoding: String.t() | nil,
          standalone: boolean | nil
        }
end

defmodule Formata.XML.CDATA do
  @moduledoc "The contents of a CDATA section, without delimiters."
  @enforce_keys [:value]
  defstruct [:value]
  @type t :: %__MODULE__{value: String.t()}
end

defmodule Formata.XML.Comment do
  @moduledoc "An XML comment, without delimiters."
  @enforce_keys [:value]
  defstruct [:value]
  @type t :: %__MODULE__{value: String.t()}
end

defmodule Formata.XML.ProcessingInstruction do
  @moduledoc "A processing instruction. Data excludes the whitespace separating it from the target."
  @enforce_keys [:target]
  defstruct [:target, data: ""]
  @type t :: %__MODULE__{target: String.t(), data: String.t()}
end

defmodule Formata.XML.Element do
  @moduledoc """
  An XML element with ordered mixed content. Each text node is one non-empty
  UTF-8 binary. Combine consecutive strings into a single text node.
  Attributes are in source order. The `namespaces` map contains only declarations
  on this tag, with `nil` as the default prefix and `""` for a default reset.
  """
  alias Formata.XML.{Attribute, CDATA, Comment, Name, ProcessingInstruction}
  @enforce_keys [:name]
  defstruct [:name, attributes: [], namespaces: %{}, children: []]
  @type child :: String.t() | t() | CDATA.t() | Comment.t() | ProcessingInstruction.t()
  @type t :: %__MODULE__{
          name: Name.t(),
          attributes: [Attribute.t()],
          namespaces: %{optional(String.t() | nil) => String.t()},
          children: [child()]
        }
end

defmodule Formata.XML.Document do
  @moduledoc """
  A single XML document. Prolog and epilog preserve comments and processing
  instructions outside the root, excluding interstitial whitespace.
  With `dtd: :internal`, `doctype` holds the parsed declaration if present.
  Serialization writes the expanded tree and omits the declaration.
  """
  alias Formata.XML.{Comment, Declaration, Element, ProcessingInstruction}
  @enforce_keys [:root]
  defstruct [:root, :declaration, :doctype, prolog: [], epilog: []]
  @type misc :: Comment.t() | ProcessingInstruction.t()
  @type t :: %__MODULE__{
          root: Element.t(),
          declaration: Declaration.t() | nil,
          doctype: Formata.XML.DTD.AST.t() | nil,
          prolog: [misc()],
          epilog: [misc()]
        }
end
