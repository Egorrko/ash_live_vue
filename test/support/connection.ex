defmodule Shop.Domain do
  use Ash.Domain, validate_config_inclusion?: false

  resources do
    resource(Shop.Connection)
  end
end

defmodule Shop.Connection do
  use Ash.Resource, domain: Shop.Domain

  attributes do
    uuid_primary_key(:id)

    attribute(:name, :string,
      allow_nil?: false,
      public?: true,
      constraints: [max_length: 8, match: ~r/^[a-z]/]
    )

    attribute(:note, :string, public?: true, constraints: [max_length: 5])

    attribute(:port, :integer,
      allow_nil?: false,
      default: 5432,
      public?: true,
      constraints: [min: 1, max: 65_535]
    )

    attribute(:engine, :atom,
      allow_nil?: false,
      public?: true,
      constraints: [one_of: [:postgres, :mysql]]
    )

    attribute(:tags, {:array, :string}, public?: true, constraints: [max_length: 2])
  end

  actions do
    create :create do
      accept([:name, :note, :port, :engine, :tags])
      argument(:secret, :string, allow_nil?: false)
      validate(string_length(:secret, min: 3))
    end
  end

  validations do
    validate(match(:note, ~r/^\d+$/))
    validate(present(:tags), where: [attribute_equals(:engine, :mysql)])
  end
end

defmodule Shop.Forms do
  use BothSides

  @browser true
  def connection, do: BothSides.Ash.form(Shop.Connection, :create)
end
