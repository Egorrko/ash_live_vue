defmodule Doc.Level do
  @moduledoc "The types that a document is made of."
  use Ash.Type.Enum, values: [:low, :high]
end

defmodule Doc.Label do
  @moduledoc "A type with its own cast: a text, or texts by language."
  use Ash.Type

  def storage_type(_), do: :map
  def constraints, do: [max_length: [type: :pos_integer]]
  def cast_input(value, _), do: {:ok, value}
  def cast_stored(value, _), do: {:ok, value}
  def dump_to_native(value, _), do: {:ok, value}
end

defmodule Doc.Size do
  use Ash.Type.NewType,
    subtype_of: :map,
    constraints: [
      fields: [
        wide_px: [type: :integer, allow_nil?: false, constraints: [min: 40, max: 1000]],
        tall_px: [type: :integer]
      ]
    ]
end

defmodule Doc.Column do
  use Ash.Resource, data_layer: :embedded

  attributes do
    attribute :name, :string, public?: true, allow_nil?: false, constraints: [max_length: 9]
    attribute :sort_by, :string, public?: true
    attribute :level, Doc.Level, public?: true, allow_nil?: false, default: :low
    attribute :size, Doc.Size, public?: true
    attribute :secret, :string
  end
end

defmodule Doc.Point do
  @moduledoc "The same sent and got."
  use Ash.Resource, data_layer: :embedded

  attributes do
    attribute :x, :integer, public?: true, allow_nil?: false, constraints: [min: 0, max: 11]
  end
end

defmodule Doc.Options.Table do
  use Ash.Resource, data_layer: :embedded

  attributes do
    attribute :type, :atom,
      public?: true,
      allow_nil?: false,
      default: :table,
      constraints: [one_of: [:table]]

    attribute :page_size, :integer,
      public?: true,
      allow_nil?: false,
      default: 50,
      constraints: [min: 10, max: 500]

    attribute :columns, {:array, Doc.Column},
      public?: true,
      allow_nil?: false,
      default: [],
      constraints: [max_length: 3]
  end
end

defmodule Doc.Options.Map do
  @moduledoc "Called as a type of TypeScript; does not keep its tag."
  use Ash.Resource, data_layer: :embedded

  attributes do
    attribute :center, Doc.Point, public?: true
  end
end

defmodule Doc.Options do
  use Ash.Type.NewType,
    subtype_of: :union,
    constraints: [
      types: [
        table: [type: Doc.Options.Table, tag: :type, tag_value: :table],
        map: [type: Doc.Options.Map, tag: :type, tag_value: :map, cast_tag?: false]
      ]
    ]
end

defmodule Doc.Branch do
  @moduledoc "Leads to itself, through `Doc.Node`."
  use Ash.Type.NewType,
    subtype_of: :map,
    constraints: [
      fields: [
        nodes: [type: {:array, Doc.Node}, allow_nil?: false, init?: false]
      ]
    ]
end

defmodule Doc.Node do
  use Ash.Resource, data_layer: :embedded

  attributes do
    attribute :id, :string, public?: true, allow_nil?: false
    attribute :title, Doc.Label, public?: true, constraints: [max_length: 200]
    attribute :below, Doc.Branch, public?: true

    attribute :tags, {:array, :string},
      public?: true,
      constraints: [max_length: 2, items: [max_length: 5]]

    attribute :value, :union,
      public?: true,
      constraints: [types: [n: [type: :integer], s: [type: :string]]]
  end
end
