defmodule Lists do
  @moduledoc """
  An application with a login, for the tables of rights: a list has an owner and members, everybody
  else is a stranger. `plant/1` makes one of the mistakes the tables are there to find.
  """
  use Ash.Domain, validate_config_inclusion?: false

  resources do
    resource Lists.User
    resource Lists.List
    resource Lists.Member
    resource Lists.Item
  end

  alias Lists.{Item, List, Member, User}

  def plant(mistake), do: :persistent_term.put(__MODULE__, mistake)
  def heal, do: :persistent_term.erase(__MODULE__)
  # the resources that data hears of: who is on a list decides what is read
  def on(resource), do: if(planted?(:deaf), do: [resource], else: [resource, Member])
  def planted?(mistake), do: :persistent_term.get(__MODULE__, nil) == mistake

  def user(name) do
    seed(User, %{email: "#{name}@example.com", hashed_password: "hash of #{name}"})
  end

  def new_list(title, owner), do: seed(List, %{title: title, owner_id: owner.id})
  def join(list, user), do: seed(Member, %{list_id: list.id, user_id: user.id})
  def item(list, title), do: seed(Item, %{title: title, list_id: list.id})

  defp seed(resource, input), do: Ash.create!(resource, input, authorize?: false, action: :seed)
end

defmodule Lists.Migration do
  @moduledoc false
  use Ecto.Migration

  def up do
    create table(:lists_users, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :email, :text, null: false
      add :hashed_password, :text, null: false
    end

    create table(:lists_lists, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :title, :text, null: false
      add :owner_id, :uuid, null: false
    end

    create table(:lists_members, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :list_id, :uuid, null: false
      add :user_id, :uuid, null: false
    end

    create table(:lists_items, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :title, :text, null: false
      add :list_id, :uuid, null: false
    end
  end
end

defmodule Lists.Planted do
  @moduledoc "Lets everybody through once its mistake is planted, as `always()` in its place would."
  use Ash.Policy.SimpleCheck

  @impl true
  def describe(opts), do: "planted: #{opts[:mistake]}"

  @impl true
  def match?(_actor, _context, opts), do: Lists.planted?(opts[:mistake])
end

defmodule Lists.AtMount do
  @moduledoc "Planted: whoever was on a list when the page was opened may go on, as a role kept in the actor does."
  use Ash.Policy.SimpleCheck

  @impl true
  def describe(_opts), do: "on a list at the mount"

  @impl true
  def match?(actor, _context, _opts),
    do: Lists.planted?(:old_actor) and match?(%{__metadata__: %{lists: [_ | _]}}, actor)
end

defmodule Lists.OnList do
  @moduledoc "The person owns the list the new item goes to, or is a member of it."
  use Ash.Policy.SimpleCheck

  @impl true
  def describe(_opts), do: "on the list"

  @impl true
  def match?(%{} = user, %{changeset: changeset}, _opts) do
    id = Ash.Changeset.get_attribute(changeset, :list_id)
    match?({:ok, %{}}, Ash.get(Lists.List, id, actor: user, not_found_error?: false))
  end

  def match?(_nobody, _context, _opts), do: false
end

defmodule Lists.Owns do
  @moduledoc false
  use Ash.Policy.SimpleCheck

  @impl true
  def describe(_opts), do: "the owner of the list"

  @impl true
  def match?(%{id: id}, %{changeset: %{data: %{owner_id: id}}}, _opts), do: true
  def match?(_other, _context, _opts), do: false
end

defmodule Lists.User do
  @moduledoc false
  use Ash.Resource, domain: Lists, data_layer: AshPostgres.DataLayer

  postgres do
    table "lists_users"
    repo Demo.Repo
  end

  actions do
    defaults [:read]
    create :seed, accept: [:email, :hashed_password]
  end

  attributes do
    uuid_primary_key :id
    attribute :email, :string, public?: true, allow_nil?: false
    attribute :hashed_password, :string, allow_nil?: false, sensitive?: true
  end
end

defmodule Lists.List do
  @moduledoc "Read by its owner and its members, renamed by the owner."
  use Ash.Resource,
    domain: Lists,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer],
    notifiers: [AshLiveVue.Notifier]

  postgres do
    table "lists_lists"
    repo Demo.Repo
  end

  actions do
    defaults [:read]
    create :seed, accept: [:title, :owner_id]
    update :rename, accept: [:title]
  end

  policies do
    policy action_type(:read) do
      authorize_if {Lists.Planted, mistake: :open_policy}
      authorize_if relates_to_actor_via(:owner)
      authorize_if relates_to_actor_via([:members, :user])
    end

    policy action(:rename) do
      authorize_if Lists.Owns
    end
  end

  attributes do
    uuid_primary_key :id
    attribute :title, :string, public?: true, allow_nil?: false, constraints: [max_length: 40]
  end

  relationships do
    belongs_to :owner, Lists.User, allow_nil?: false
    has_many :members, Lists.Member
  end
end

defmodule Lists.Member do
  @moduledoc false
  use Ash.Resource,
    domain: Lists,
    data_layer: AshPostgres.DataLayer,
    notifiers: [AshLiveVue.Notifier]

  postgres do
    table "lists_members"
    repo Demo.Repo
  end

  actions do
    defaults [:read, :destroy]
    create :seed, accept: [:list_id, :user_id]
  end

  attributes do
    uuid_primary_key :id
  end

  relationships do
    belongs_to :list, Lists.List, allow_nil?: false
    belongs_to :user, Lists.User, allow_nil?: false
  end
end

defmodule Lists.Item do
  @moduledoc "Read, added and deleted by everybody on its list."
  use Ash.Resource,
    domain: Lists,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer],
    notifiers: [AshLiveVue.Notifier]

  postgres do
    table "lists_items"
    repo Demo.Repo
  end

  actions do
    defaults [:read, :destroy]
    create :seed, accept: [:title, :list_id]

    create :add do
      accept [:title, :list_id]

      validate fn changeset, _ ->
        id = Ash.Changeset.get_attribute(changeset, :list_id)

        if Lists.planted?(:rule) and Ash.get!(Lists.List, id, authorize?: false).title == "Theirs",
          do: {:error, field: :list_id, message: "is full"},
          else: :ok
      end
    end
  end

  policies do
    policy action_type([:read, :destroy]) do
      authorize_if Lists.AtMount
      authorize_if {Lists.Planted, mistake: :open_policy}
      authorize_if relates_to_actor_via([:list, :owner])
      authorize_if relates_to_actor_via([:list, :members, :user])
    end

    policy action(:add) do
      authorize_if {Lists.Planted, mistake: :any_list}
      authorize_if Lists.OnList
    end
  end

  attributes do
    uuid_primary_key :id
    attribute :title, :string, public?: true, allow_nil?: false, constraints: [max_length: 40]
  end

  relationships do
    belongs_to :list, Lists.List, public?: true, allow_nil?: false
  end
end

defmodule Lists.Login do
  @moduledoc "Who is signed in; nobody is sent to the login."
  import Phoenix.LiveView

  def on_mount(:default, _params, session, socket) do
    if id = session["user"] do
      user = Ash.get!(Lists.User, id, authorize?: false)
      on = for m <- Ash.read!(Lists.Member, authorize?: false), m.user_id == id, do: m.list_id
      user = Ash.Resource.put_metadata(user, :lists, on)
      {:cont, Phoenix.Component.assign(socket, :current_user, user)}
    else
      {:halt, redirect(socket, to: "/login")}
    end
  end
end

defmodule Lists.ListsLive do
  @moduledoc "The lists of a person: those they own, and those they are on."
  use Phoenix.LiveView
  use AshLiveVue
  import LiveVue

  alias Lists.List
  require Ash.Query

  on_mount Lists.Login

  data :mine, &__MODULE__.mine/1, on: [List]
  data :shared, &__MODULE__.shared/1, on: [List]

  def mount(_params, _session, socket), do: {:ok, AshLiveVue.load(socket)}

  def render(assigns) do
    ~H"""
    <.vue v-component="Lists" v-socket={@socket} v-ssr={false} mine={@mine} shared={@shared} />
    """
  end

  def mine(%{current_user: user}) do
    if Lists.planted?(:no_filter),
      do: read(List, user),
      else: List |> Ash.Query.filter(owner_id == ^user.id) |> read(user)
  end

  def shared(%{current_user: user}),
    do: List |> Ash.Query.filter(owner_id != ^user.id) |> read(user)

  defp read(query, user) do
    with {:ok, lists} <- Ash.read(query, actor: user),
         do: {:ok, Enum.map(lists, &%{id: &1.id, title: &1.title})}
  end
end

defmodule Lists.ListLive do
  @moduledoc "One list, by its address."
  use Phoenix.LiveView
  use AshLiveVue
  import LiveVue

  alias Lists.{Item, List}
  require Ash.Query

  on_mount Lists.Login

  data :list, &__MODULE__.list/1, on: Lists.on(List)
  data :items, &__MODULE__.items/1, on: Lists.on(Item)

  act :rename_list, List, :rename, instant: true
  act :add_item, Item, :add
  act :delete_item, Item, :destroy, instant: true

  def mount(%{"id" => id}, _session, socket) do
    user = socket.assigns.current_user

    case Ash.get(List, id, actor: user, authorize?: not Lists.planted?(:open_address)) do
      {:ok, list} -> {:ok, socket |> assign(list_id: list.id) |> AshLiveVue.load()}
      {:error, error} -> away(socket, error, Lists.planted?(:dies))
    end
  end

  def render(assigns) do
    ~H"""
    <.vue v-component="List" v-socket={@socket} v-ssr={false} list={@list} items={@items} />
    """
  end

  defp away(socket, _error, false), do: {:ok, redirect(socket, to: "/lists")}
  defp away(_socket, error, true), do: raise(error)

  def list(%{current_user: user, list_id: id}) do
    opts = [actor: user, load: [:owner], authorize?: not Lists.planted?(:open_address)]

    with {:ok, list} <- Ash.get(List, id, opts) do
      owner = Map.take(list.owner, [:email] ++ secret())
      {:ok, %{id: list.id, title: list.title, owner: owner}}
    end
  end

  defp secret, do: if(Lists.planted?(:extra_field), do: [:hashed_password], else: [])

  def items(%{current_user: user, list_id: id}) do
    query = if Lists.planted?(:no_actor), do: Item, else: Ash.Query.filter(Item, list_id == ^id)

    with {:ok, items} <- Ash.read(query, actor: user, authorize?: not Lists.planted?(:no_actor)),
         do: {:ok, Enum.map(items, &%{id: &1.id, title: &1.title})}
  end
end

defmodule Lists.LogLive do
  @moduledoc "Everything that comes late: a task that loads the screen, async data by pages, a stream."
  use Phoenix.LiveView
  use AshLiveVue
  import LiveVue

  alias Lists.Item
  require Ash.Query

  on_mount Lists.Login

  state :offset, 0

  data :page, &__MODULE__.page/1,
    on: [:offset | Lists.on(Item)],
    async: true,
    loading: &__MODULE__.nothing/1

  data :count, &__MODULE__.count/1, on: Lists.on(Item)
  act :delete_item, Item, :destroy

  def mount(_params, _session, socket) do
    socket = socket |> stream(:log, []) |> assign(count: nil, page: nil)
    assigns = Map.take(socket.assigns, [:current_user])

    if connected?(socket),
      do: {:ok, start_async(socket, :load, fn -> read(assigns, 0) end)},
      else: {:ok, socket}
  end

  # the async data starts when the first task is done
  def handle_async(:load, {:ok, {:ok, items}}, socket),
    do: {:noreply, socket |> stream(:log, items) |> AshLiveVue.load()}

  def render(assigns) do
    ~H"""
    <.vue v-component="Log" v-socket={@socket} v-ssr={false} page={@page} count={@count} log={@streams.log} />
    """
  end

  def nothing(_assigns), do: nil
  def page(assigns), do: read(assigns, assigns.offset)

  def count(%{current_user: user}), do: Ash.count(Item, actor: user)

  defp read(%{current_user: user}, offset) do
    query = Item |> Ash.Query.sort(:title) |> Ash.Query.limit(2) |> Ash.Query.offset(offset)
    late = Lists.planted?(:late)

    with {:ok, items} <- Ash.read(query, actor: user, authorize?: not late),
         do: {:ok, Enum.map(items, &%{id: &1.id, title: &1.title})}
  end
end

defmodule Lists.AboutLive do
  @moduledoc "In no table of rights: the same for everybody."
  use Phoenix.LiveView
  use AshLiveVue

  def mount(_params, _session, socket), do: {:ok, socket}
  def render(assigns), do: ~H"<p>About</p>"
end

defmodule Lists.Router do
  @moduledoc false
  use Phoenix.Router
  import Phoenix.LiveView.Router

  scope "/", Lists do
    live "/lists", ListsLive
    live "/lists/:id", ListLive
    live "/log", LogLive
    live "/about", AboutLive
  end
end
