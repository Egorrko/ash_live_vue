defmodule Tools do
  @moduledoc """
  A store of tools for `AshLiveVue.AtOnce`: the same rules written so that two people at once get
  past them, and so that the database keeps them.
  """
  use Ash.Domain, validate_config_inclusion?: false

  resources do
    resource Tools.Tool
    resource Tools.Grant
    resource Tools.Kept
    resource Tools.Note
  end

  def tool(name \\ "drill"), do: Ash.create!(Tools.Tool, %{name: name}, authorize?: false)
end

defmodule Tools.Migration do
  @moduledoc false
  use Ecto.Migration

  def up do
    create table(:tools_tools, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :number, :bigserial, null: false
      add :name, :text, null: false
      add :status, :text, null: false, default: "free"
      add :label, :text, generated: "ALWAYS AS (upper(name)) STORED"
    end

    for name <- [:tools_grants, :tools_kept] do
      create table(name, primary_key: false) do
        add :id, :uuid, primary_key: true
        add :tool_id, references(:tools_tools, type: :uuid, on_delete: :delete_all), null: false
        add :person, :text, null: false
        add :returned_at, :utc_datetime_usec
      end
    end

    create unique_index(:tools_kept, [:tool_id],
             where: "returned_at IS NULL",
             name: "tools_kept_one_open_index"
           )

    create table(:tools_notes) do
      add :tool_id, references(:tools_tools, type: :uuid, on_delete: :delete_all), null: false
      add :text, :text, null: false
    end
  end
end

defmodule Tools.Boxes do
  @moduledoc "A parent whose name comes before that of its child, with no cascade: `places` and `users`."
  use Ecto.Migration

  def up do
    create table(:tools_boxes) do
      add :name, :text, null: false
    end

    alter table(:tools_tools) do
      add :box_id, references(:tools_boxes)
    end
  end
end

defmodule Tools.Pages do
  @moduledoc "What is written about a tool: one document, changed by parts."
  use Ecto.Migration

  def up do
    alter table(:tools_tools) do
      add :page, :map, null: false, default: %{}
      add :version, :integer, null: false, default: 0
      add :place, :text
    end
  end
end

defmodule Tools.Told do
  @moduledoc "Tells the test of each notification, as one that sends a letter would."
  use Ash.Notifier

  @impl true
  def notify(%{resource: resource}) do
    for pid <- [self() | Process.get(:"$callers", [])], do: send(pid, {:told, resource})
    :ok
  end
end

defmodule Tools.Tool do
  @moduledoc false
  use Ash.Resource,
    domain: Tools,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer],
    notifiers: [AshLiveVue.Notifier, Tools.Told]

  postgres do
    table "tools_tools"
    repo Demo.Repo
  end

  actions do
    defaults [:read, :destroy, create: [:name]]

    # looks at the record that it has read
    update :take do
      accept []
      require_atomic? false

      validate fn changeset, _ ->
        if changeset.data.status == :free, do: :ok, else: {:error, "The tool is taken"}
      end

      change set_attribute(:status, :taken)
    end

    update :take_if_free do
      accept []
      change filter(expr(status == :free))
      change set_attribute(:status, :taken)
    end

    update :take_locked do
      accept []
      require_atomic? false
      change get_and_lock_for_update()

      change before_action(fn changeset, _ ->
               if changeset.data.status == :free,
                 do: changeset,
                 else: Ash.Changeset.add_error(changeset, "The tool is taken")
             end)

      change set_attribute(:status, :taken)
    end

    update :rename do
      accept [:name]
    end

    # both fields are columns: an UPDATE writes the one that was sent
    update :edit do
      accept [:name, :place]
    end

    update :rename_same do
      accept [:name]
      argument :version, :integer, allow_nil?: false
      change filter(expr(version == ^arg(:version)))
      change atomic_update(:version, expr(version + 1))
    end

    # three inputs a person may leave out
    update :edit_same do
      accept [:name, :place, :status]
      argument :version, :integer, allow_nil?: false
      change filter(expr(version == ^arg(:version)))
      change atomic_update(:version, expr(version + 1))
    end

    # the document as it was read, with one part changed
    update :write do
      accept []
      require_atomic? false
      argument :title, :string
      argument :text, :string
      change before_action(&__MODULE__.write/2)
    end

    update :write_locked do
      accept []
      require_atomic? false
      argument :title, :string
      argument :text, :string
      change get_and_lock_for_update()
      change before_action(&__MODULE__.write/2)
    end

    update :give_back do
      accept []
      change set_attribute(:status, :free)
    end

    # one at a time, and each takes its time
    update :slow do
      accept []
      require_atomic? false
      change get_and_lock_for_update()

      change before_action(fn changeset, _ ->
               Process.sleep(300)
               changeset
             end)
    end
  end

  policies do
    policy always() do
      authorize_if always()
    end
  end

  attributes do
    uuid_primary_key :id
    attribute :name, :string, public?: true, allow_nil?: false

    attribute :status, :atom,
      public?: true,
      allow_nil?: false,
      default: :free,
      constraints: [one_of: [:free, :taken]]

    attribute :place, :string, public?: true
    attribute :page, :map, default: %{}
    attribute :version, :integer, default: 0
  end

  def write(changeset, _context) do
    parts = for {key, value} <- changeset.arguments, into: %{}, do: {to_string(key), value}
    page = Map.merge(changeset.data.page, parts)
    Ash.Changeset.force_change_attribute(changeset, :page, page)
  end
end

defmodule Tools.Free do
  @moduledoc "Looks first; the row is written later."
  use Ash.Resource.Validation
  require Ash.Query

  @impl true
  def validate(%{resource: resource} = changeset, _opts, _context) do
    tool = Ash.Changeset.get_attribute(changeset, :tool_id)

    if resource
       |> Ash.Query.filter(tool_id == ^tool and is_nil(returned_at))
       |> Ash.exists?(authorize?: false),
       do: {:error, field: :tool_id, message: "The tool is taken"},
       else: :ok
  end
end

defmodule Tools.Grant do
  @moduledoc "Given to one person at a time, as only the validation says."
  use Ash.Resource,
    domain: Tools,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer],
    notifiers: [AshLiveVue.Notifier, Tools.Told]

  postgres do
    table "tools_grants"
    repo Demo.Repo
  end

  actions do
    defaults [:read]

    create :grant do
      accept [:tool_id, :person]
      validate Tools.Free
    end
  end

  policies do
    policy always() do
      authorize_if always()
    end
  end

  attributes do
    uuid_primary_key :id
    attribute :person, :string, public?: true, allow_nil?: false
    attribute :returned_at, :utc_datetime_usec, public?: true
  end

  relationships do
    belongs_to :tool, Tools.Tool, public?: true, allow_nil?: false, attribute_writable?: true
  end
end

defmodule Tools.Kept do
  @moduledoc "Given to one person at a time, as the database says too."
  use Ash.Resource,
    domain: Tools,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer],
    notifiers: [AshLiveVue.Notifier, Tools.Told]

  postgres do
    table "tools_kept"
    repo Demo.Repo
    identity_wheres_to_sql one_open: "returned_at IS NULL"
  end

  actions do
    defaults [:read]

    create :grant do
      accept [:tool_id, :person]
      validate Tools.Free
    end
  end

  policies do
    policy always() do
      authorize_if always()
    end
  end

  attributes do
    uuid_primary_key :id
    attribute :person, :string, public?: true, allow_nil?: false
    attribute :returned_at, :utc_datetime_usec, public?: true
  end

  relationships do
    belongs_to :tool, Tools.Tool, public?: true, allow_nil?: false, attribute_writable?: true
  end

  identities do
    identity :one_open, [:tool_id], where: expr(is_nil(returned_at)), message: "The tool is taken"
  end
end

defmodule Tools.Note do
  @moduledoc "As many as one likes; or five."
  use Ash.Resource,
    domain: Tools,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer],
    notifiers: [AshLiveVue.Notifier, Tools.Told]

  require Ash.Query

  postgres do
    table "tools_notes"
    repo Demo.Repo
  end

  actions do
    defaults [:read]

    create :add do
      accept [:tool_id, :text]
    end

    create :add_of_five do
      accept [:tool_id, :text]
      change before_action(&__MODULE__.count/2)
    end

    create :add_of_five_locked do
      accept [:tool_id, :text]

      change before_action(fn changeset, context ->
               id = Ash.Changeset.get_attribute(changeset, :tool_id)
               Ash.get!(Tools.Tool, id, lock: :for_update, authorize?: false)
               count(changeset, context)
             end)
    end
  end

  policies do
    policy always() do
      authorize_if always()
    end
  end

  attributes do
    integer_primary_key :id
    attribute :text, :string, public?: true, allow_nil?: false
  end

  relationships do
    belongs_to :tool, Tools.Tool, public?: true, allow_nil?: false, attribute_writable?: true
  end

  def count(changeset, _context) do
    tool = Ash.Changeset.get_attribute(changeset, :tool_id)

    if __MODULE__ |> Ash.Query.filter(tool_id == ^tool) |> Ash.count!(authorize?: false) < 5,
      do: changeset,
      else: Ash.Changeset.add_error(changeset, "Five notes are enough")
  end
end
