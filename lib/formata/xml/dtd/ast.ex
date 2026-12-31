defmodule Formata.XML.DTD.AST.Entity do
  @moduledoc """
  An internal general entity declaration. `value` is the text between the
  quotes, before line ending normalization and reference processing.
  `offset` points to the opening `<`, and `value_offset` to the start of
  the quoted content. See `Formata.XML.DTD.AST` for offset units.
  """

  @enforce_keys [:name, :value, :offset, :value_offset]
  defstruct [:name, :value, :offset, :value_offset]

  @type t :: %__MODULE__{
          name: String.t(),
          value: String.t(),
          offset: non_neg_integer(),
          value_offset: non_neg_integer()
        }
end

defmodule Formata.XML.DTD.AST.Attribute do
  @moduledoc """
  One attribute definition from an `ATTLIST` declaration. `element` and
  `name` retain their lexical prefixes. Defaults preserve the text between
  quotes before normalization and reference processing.

  `offset` points to the attribute name, and `value_offset` to the start
  of the quoted content when a default is present. See `Formata.XML.DTD.AST`
  for offset units.
  """

  @enforce_keys [:element, :name, :type, :default, :offset]
  defstruct [:element, :name, :type, :default, :offset, :value_offset]

  @type attribute_type ::
          :cdata
          | :id
          | :idref
          | :idrefs
          | :entity
          | :entities
          | :nmtoken
          | :nmtokens
          | {:enumeration | :notation, [String.t(), ...]}
  @type default :: :implied | :required | {:fixed | :value, String.t()}
  @type t :: %__MODULE__{
          element: String.t(),
          name: String.t(),
          type: attribute_type(),
          default: default(),
          offset: non_neg_integer(),
          value_offset: non_neg_integer() | nil
        }
end

defmodule Formata.XML.DTD.AST.Element do
  @moduledoc """
  An element declaration with its parsed content model. An empty mixed
  list represents `(#PCDATA)`. The occurrence operators `?`, `*` and `+`
  wrap their operand in `:optional`, `:zero_or_more` and `:one_or_more`
  respectively. A single child in parentheses forms a one-item sequence.

  `offset` points to the opening `<`. See `Formata.XML.DTD.AST` for offset units.
  """

  @enforce_keys [:name, :model, :offset]
  defstruct [:name, :model, :offset]

  @type model ::
          :empty
          | :any
          | {:mixed, [String.t()]}
          | {:name, String.t()}
          | {:sequence | :choice, [model(), ...]}
          | {:optional | :zero_or_more | :one_or_more, model()}
  @type t :: %__MODULE__{name: String.t(), model: model(), offset: non_neg_integer()}
end

defmodule Formata.XML.DTD.AST do
  @moduledoc """
  A parsed document type declaration. The root name retains its lexical
  prefix. Declarations occur in source order, with each attribute definition
  in an `ATTLIST` represented separately. Comments and processing instructions
  are skipped. Repeated declarations are retained.

  All offsets here are zero-based UTF-8 byte positions relative to the
  opening `<` of `<!DOCTYPE`, before line ending normalization.
  """

  alias Formata.XML.DTD.AST.{Attribute, Element, Entity}

  @enforce_keys [:name]
  defstruct [:name, declarations: []]

  @type declaration :: Attribute.t() | Element.t() | Entity.t()
  @type t :: %__MODULE__{name: String.t(), declarations: [declaration()]}
end
