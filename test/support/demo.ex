defmodule Demo.Repo do
  @moduledoc "The application the screens of the tests live in: teams, people, their rights."
  use AshPostgres.Repo, otp_app: :ash_live_vue

  def installed_extensions, do: ["ash-functions"]
  def min_pg_version, do: %Version{major: 14, minor: 0, patch: 0}
end

defmodule Demo.Migration do
  @moduledoc false
  use Ecto.Migration

  def up do
    create table(:people, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :admin, :boolean, null: false, default: false
    end

    create table(:teams, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :name, :text, null: false
      add :description, :text
    end

    AshLiveVue.Once.create_table()
  end
end

defmodule Demo.Person do
  @moduledoc false
  use Ash.Resource, domain: Demo, data_layer: AshPostgres.DataLayer

  postgres do
    table "people"
    repo Demo.Repo
  end

  actions do
    defaults [:read, create: [:admin]]
  end

  attributes do
    uuid_primary_key :id
    attribute :admin, :boolean, public?: true, allow_nil?: false, default: false
  end
end

defmodule Demo.Team do
  @moduledoc "Read by everyone, changed by an admin."
  use Ash.Resource,
    domain: Demo,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer],
    notifiers: [AshLiveVue.Notifier]

  postgres do
    table "teams"
    repo Demo.Repo
  end

  actions do
    default_accept [:name, :description]
    defaults [:read, :create, :update, :destroy]

    update :broken do
      accept []
      require_atomic? false
      change fn _, _ -> raise "postgres://root:hunter2@db/prod" end
    end
  end

  policies do
    policy action_type(:read) do
      authorize_if always()
    end

    policy action_type([:create, :update, :destroy]) do
      authorize_if actor_attribute_equals(:admin, true)
    end
  end

  attributes do
    uuid_primary_key :id
    attribute :name, :string, public?: true, allow_nil?: false
    attribute :description, :string, public?: true
  end
end

defmodule Demo do
  @moduledoc false
  use Ash.Domain

  def migrations,
    do: [
      {1, Demo.Migration},
      {2, Cases.Migration},
      {3, Tools.Migration},
      {4, Lists.Migration},
      {5, Tools.Boxes},
      {6, Tools.Pages}
    ]

  resources do
    resource Demo.Person
    resource Demo.Team
  end
end

defmodule Demo.Loose do
  @moduledoc "The domain of the resources that a test declares for itself."
  use Ash.Domain, validate_config_inclusion?: false

  resources do
    allow_unregistered? true
  end
end

defmodule Demo.Endpoint do
  @moduledoc false
  use Phoenix.Endpoint, otp_app: :ash_live_vue

  socket "/live", Phoenix.LiveView.Socket
  plug Lists.Router
end

defmodule Demo.Load do
  @moduledoc "The data of a screen read in a task, as an application may do; `@loaded` until then is false."
  import Phoenix.Component, only: [assign: 2]
  import Phoenix.LiveView

  def connected(socket, skeleton, load) do
    # the load needs the whole socket
    work = fn -> Map.drop(load.(socket).assigns, [:__changed__, :flash]) end
    waiting = socket |> assign(skeleton) |> assign(loaded: false)

    if connected?(socket) do
      waiting
      |> attach_hook(:load, :handle_async, &loaded/3)
      |> start_async(:load, work)
    else
      waiting
    end
  end

  defp loaded(:load, {:ok, assigns}, socket),
    do: {:halt, socket |> assign(assigns) |> assign(loaded: true)}

  defp loaded(_name, _result, socket), do: {:cont, socket}
end

defmodule Demo.Case do
  @moduledoc "A test with a page and a database that is rolled back."
  use ExUnit.CaseTemplate

  alias Ecto.Adapters.SQL.Sandbox

  using do
    quote do
      @endpoint Demo.Endpoint
      import Demo.Case
      import Phoenix.LiveViewTest
      alias Demo.{Person, Repo, Team}
    end
  end

  setup tags do
    pid = Sandbox.start_owner!(Demo.Repo, shared: not tags[:async])
    on_exit(fn -> Sandbox.stop_owner(pid) end)
    {:ok, conn: Phoenix.ConnTest.build_conn()}
  end

  def person(opts \\ []), do: Ash.create!(Demo.Person, Map.new(opts), authorize?: false)
  def team(name), do: Ash.create!(Demo.Team, %{name: name}, authorize?: false)
  def unique(name), do: "#{name} #{System.unique_integer([:positive])}"

  def count(name),
    do: Demo.Team |> Ash.read!(authorize?: false) |> Enum.count(&(&1.name == name))
end
