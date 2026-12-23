defmodule Cases do
  @moduledoc """
  The application of `test/ash_live_vue/cases`: what went wrong in live applications, tried on the
  library. People have roles, are members of boards, and a board has cards.

  `meanwhile/1` says what happens elsewhere while a loader has its rows in hand.
  """
  use Ash.Domain, validate_config_inclusion?: false

  resources do
    resource Cases.Person
    resource Cases.Board
    resource Cases.Member
    resource Cases.Card
    resource Cases.Notice
  end

  alias Cases.{Card, Member, Person}

  def somebody(role \\ :reader), do: Ash.create!(Person, %{role: role}, authorize?: false)
  def again(person), do: Ash.get!(Person, person.id, authorize?: false)
  def role(person, role), do: Ash.update!(again(person), %{role: role}, authorize?: false)

  def join(person, board),
    do: Ash.create!(Member, %{person_id: person.id, board_id: board}, authorize?: false)

  def leave(member), do: Ash.destroy!(member, authorize?: false)

  def card(board, title, more \\ %{}),
    do: Ash.create!(Card, Map.merge(%{board_id: board, title: title}, more), authorize?: false)

  def change(card, input), do: Ash.update!(card, input, authorize?: false)
  def stored(card), do: Ash.get!(Card, card.id, authorize?: false)

  @doc "What the loaders do between the reading and the return: `fun` gets the name and the assigns."
  def meanwhile(fun), do: :persistent_term.put(__MODULE__, fun)
  def nothing_meanwhile, do: :persistent_term.erase(__MODULE__)

  @doc "A loader: tells the test of the reading, and waits for what happens meanwhile."
  def read(name, %{test: test} = assigns, fun) do
    rows = fun.()
    send(test, {:read, name, self()})
    # in a process of its own: a screen does not hear what it has done itself
    if f = :persistent_term.get(__MODULE__, nil),
      do: fn -> f.(name, assigns) end |> Task.async() |> Task.await(:infinity)

    rows
  end

  @doc "The names that were read since the last call."
  def reads(names \\ []) do
    receive do
      {:read, name, _pid} -> reads([name | names])
    after
      0 -> Enum.reverse(names)
    end
  end
end

defmodule Cases.Migration do
  @moduledoc false
  use Ecto.Migration

  def up do
    create table(:cases_people, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :role, :text, null: false
    end

    create table(:cases_boards, primary_key: false) do
      add :id, :uuid, primary_key: true
    end

    create table(:cases_members, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :person_id, :uuid, null: false
      add :board_id, :uuid, null: false
    end

    create table(:cases_cards, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :board_id, :uuid, null: false
      add :title, :text, null: false
      add :note, :text
      add :kind, :text, null: false, default: "task"
      add :points, :bigint
      add :price, :decimal
      add :due, :date
      add :tags, {:array, :text}
    end

    create table(:cases_notices, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :text, :text, null: false
    end
  end
end

defmodule Cases.Person do
  @moduledoc false
  use Ash.Resource,
    domain: Cases,
    data_layer: AshPostgres.DataLayer,
    notifiers: [AshLiveVue.Notifier]

  postgres do
    table "cases_people"
    repo Demo.Repo
  end

  actions do
    defaults [:read, :destroy, create: [:role], update: [:role]]
  end

  attributes do
    uuid_primary_key :id

    attribute :role, :atom,
      public?: true,
      allow_nil?: false,
      constraints: [one_of: [:reader, :admin, :blocked]]
  end
end

defmodule Cases.Board do
  @moduledoc false
  use Ash.Resource, domain: Cases, data_layer: AshPostgres.DataLayer

  postgres do
    table "cases_boards"
    repo Demo.Repo
  end

  attributes do
    uuid_primary_key :id
  end
end

defmodule Cases.Member do
  @moduledoc false
  use Ash.Resource,
    domain: Cases,
    data_layer: AshPostgres.DataLayer,
    notifiers: [AshLiveVue.Notifier]

  postgres do
    table "cases_members"
    repo Demo.Repo
  end

  actions do
    defaults [:read, :destroy, create: [:person_id, :board_id]]
  end

  attributes do
    uuid_primary_key :id
  end

  relationships do
    belongs_to :board, Cases.Board, public?: true, allow_nil?: false, attribute_writable?: true

    belongs_to :person, Cases.Person,
      public?: true,
      allow_nil?: false,
      attribute_writable?: true
  end
end

defmodule Cases.MayWrite do
  @moduledoc "The person is a member of the board that the new card goes to."
  use Ash.Policy.SimpleCheck
  require Ash.Query

  @impl true
  def describe(_opts), do: "a member of the board"

  @impl true
  def match?(%{id: id}, %{changeset: changeset}, _opts) do
    board = Ash.Changeset.get_attribute(changeset, :board_id)

    Cases.Member
    |> Ash.Query.filter(person_id == ^id and board_id == ^board)
    |> Ash.exists?(authorize?: false)
  end

  def match?(_actor, _context, _opts), do: false
end

defmodule Cases.Card do
  @moduledoc "Seen and changed by the members of its board."
  use Ash.Resource,
    domain: Cases,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer],
    notifiers: [AshLiveVue.Notifier]

  postgres do
    table "cases_cards"
    repo Demo.Repo
  end

  actions do
    default_accept [:title, :note, :kind, :points, :price, :due, :tags]
    defaults [:read, :update, :destroy]

    create :create do
      primary? true
      accept [:title, :note, :kind, :points, :price, :due, :tags, :board_id]
    end

    update :move, accept: [:board_id]

    # somebody is quicker: the record goes between its reading and its change
    update :late do
      accept [:title]
      require_atomic? false
      change before_action(&__MODULE__.meanwhile/2)
    end

    destroy :late_destroy do
      require_atomic? false
      change before_action(&__MODULE__.meanwhile/2)
    end

    # as `optimistic_lock` when another was quicker: the condition holds for no row
    update :locked do
      accept [:title]
      require_atomic? false
      change filter(expr(title == "never"))
    end

    # the change is made, then something fails: all of it is taken back
    update :fails_after do
      accept [:title]
      require_atomic? false

      change after_action(fn _changeset, _card, _context ->
               {:error,
                Ash.Error.Changes.InvalidAttribute.exception(field: :title, message: "no")}
             end)
    end
  end

  policies do
    policy action_type([:read, :update, :destroy]) do
      authorize_if expr(
                     exists(
                       Cases.Member,
                       board_id == parent(board_id) and person_id == ^actor(:id)
                     )
                   )
    end

    policy action_type(:create) do
      authorize_if Cases.MayWrite
    end
  end

  attributes do
    uuid_primary_key :id
    attribute :title, :string, public?: true, allow_nil?: false, constraints: [max_length: 80]
    attribute :note, :string, public?: true

    attribute :kind, :atom,
      public?: true,
      allow_nil?: false,
      default: :task,
      constraints: [one_of: [:task, :bug]]

    attribute :points, :integer, public?: true
    attribute :price, :decimal, public?: true
    attribute :due, :date, public?: true
    attribute :tags, {:array, :string}, public?: true
  end

  relationships do
    belongs_to :board, Cases.Board, public?: true, allow_nil?: false, attribute_writable?: true
  end

  def meanwhile(changeset, _context) do
    if f = :persistent_term.get(Cases, nil), do: f.(:act, changeset)
    changeset
  end
end

defmodule Cases.Notice do
  @moduledoc "Its policy reads the role of the person, a field of the actor."
  use Ash.Resource,
    domain: Cases,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer],
    notifiers: [AshLiveVue.Notifier]

  postgres do
    table "cases_notices"
    repo Demo.Repo
  end

  actions do
    defaults [:read, create: [:text], update: [:text]]
  end

  policies do
    policy always() do
      authorize_if actor_attribute_equals(:role, :admin)
    end
  end

  attributes do
    uuid_primary_key :id
    attribute :text, :string, public?: true, allow_nil?: false
  end
end

defmodule Cases.Case do
  @moduledoc "A test of a case: `open/3` a screen as a person, `act/3` as the page."
  use ExUnit.CaseTemplate

  using do
    quote do
      use Demo.Case, async: false
      import Cases, except: [read: 3]
      import Cases.Case
      alias Cases.{Card, Member, Notice}
    end
  end

  setup do
    on_exit(&Cases.nothing_meanwhile/0)
    {:ok, board: Ecto.UUID.generate()}
  end

  @doc "The session of a screen; `Cases.Case.mounted/2` takes it."
  def session(person, board),
    do: %{"user" => person.id, "board" => board, "test" => :erlang.pid_to_list(self())}

  def mounted(%{"user" => id, "board" => board, "test" => test}, socket) do
    user = Ash.get!(Cases.Person, id, authorize?: false)

    Phoenix.Component.assign(socket,
      current_user: user,
      board: board,
      test: :erlang.list_to_pid(test)
    )
  end

  # the endpoint is an attribute of the test
  defmacro open(conn, screen, person, board) do
    quote do
      {:ok, view, _html} =
        live_isolated(unquote(conn), unquote(screen),
          session: session(unquote(person), unquote(board))
        )

      view
    end
  end

  @doc "The page after what has been told elsewhere has come: 50 ms are waited for more of it."
  def settled(view, wait \\ 200) do
    Process.sleep(wait)
    shown(view)
  end

  @doc "What the page says, without the long attributes of its root."
  def shown(view),
    do: view |> Phoenix.LiveViewTest.render() |> String.replace(~r/^<div[^>]*>/, "")

  @doc "The page when its tasks are done."
  def done(view) do
    Phoenix.LiveViewTest.render_async(view, 5_000)
    shown(view)
  end

  def alive?(view), do: Process.alive?(view.pid)
end
