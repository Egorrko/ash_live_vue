defmodule AshLiveVue.TogetherTest do
  @moduledoc "Two people change one record: who has not seen the other's change does not write over it."
  # some of it is committed to the database, where the tests beside it would see it
  use Demo.Case, async: false

  import ExUnit.CaptureLog

  alias AshLiveVue.{Act, Gen}
  alias Ecto.Adapters.SQL.Sandbox

  defmodule Stage do
    use Ash.Type.Enum, values: [:draft, :open, :done]
  end

  defmodule Plan do
    use Ash.Resource,
      domain: Demo.Loose,
      data_layer: AshPostgres.DataLayer,
      authorizers: [Ash.Policy.Authorizer],
      notifiers: [AshLiveVue.Notifier]

    postgres do
      table "plans"
      repo Demo.Repo
    end

    actions do
      default_accept :*
      defaults [:read, :destroy, :create, update: :*]

      update :save do
        accept [:name, :text, :share, :starts_on, :stage, :meta]
        require_atomic? false
        argument :comment, :string
        # a rule of the action that reads the record
        validate fn changeset, _ ->
          if Ash.Changeset.get_attribute(changeset, :name) == "bad",
            do: {:error, field: :name, message: "is bad"},
            else: :ok
        end
      end

      update :by_hand do
        accept [:name]
        manual fn changeset, _ -> {:ok, changeset.data} end
      end
    end

    policies do
      policy always() do
        authorize_if always()
      end
    end

    field_policies do
      field_policy :secret do
        authorize_if actor_attribute_equals(:admin, true)
      end

      field_policy :* do
        authorize_if always()
      end
    end

    attributes do
      uuid_primary_key :id
      attribute :name, :string, public?: true
      attribute :text, :string, public?: true, constraints: [allow_empty?: true, trim?: false]
      attribute :share, :integer, public?: true
      attribute :price, :decimal, public?: true
      attribute :starts_on, :date, public?: true
      attribute :at, :utc_datetime_usec, public?: true
      attribute :stage, Stage, public?: true
      attribute :kind, :atom, public?: true, constraints: [one_of: [:big, :small]]
      attribute :open, :boolean, public?: true
      attribute :tags, {:array, :string}, public?: true
      attribute :meta, :map, public?: true
      attribute :secret, :string, public?: true
    end
  end

  defmodule Real do
    @moduledoc "On a connection of its own, committed: the process of a test keeps to its own one."
    def run(fun), do: fn -> Sandbox.unboxed_run(Repo, fun) end |> Task.async() |> Task.await()
    def query(sql, params), do: run(fn -> Repo.query!(sql, params) end)
  end

  # the teams table, whose record another person changes after this one has read it
  defmodule Raced do
    use Ash.Resource, domain: Demo.Loose, data_layer: AshPostgres.DataLayer

    postgres do
      table "teams"
      repo Demo.Repo
    end

    actions do
      defaults [:read]

      update :update do
        accept [:name, :description]
        require_atomic? false
        argument :other, :string, public?: false
        argument :field, :string, public?: false, default: "name"

        change before_action(fn changeset, _ ->
                 if other = changeset.arguments[:other] do
                   set = "UPDATE teams SET #{changeset.arguments.field} = $1 WHERE id = $2"
                   Real.query(set, [other, Ecto.UUID.dump!(changeset.data.id)])
                 end

                 changeset
               end)
      end
    end

    attributes do
      uuid_primary_key :id
      attribute :name, :string, public?: true
      attribute :description, :string, public?: true
    end
  end

  defmodule Screen do
    use Phoenix.LiveView
    use AshLiveVue

    data :plans, &plans/1, on: [Plan]

    act :save, Plan, :save, once: true
    act :change, Plan, :update
    act :create, Plan, :create
    act :by_hand, Plan, :by_hand
    act :delete, Plan, :destroy

    def mount(_params, %{"actor" => actor}, socket),
      do: {:ok, socket |> assign(:current_user, actor) |> AshLiveVue.load()}

    def render(assigns), do: ~H"<div>{length(@plans)}</div>"

    defp plans(%{current_user: user}), do: Ash.read(Plan, actor: user)
  end

  # the screen has an `act` of its own
  import AshLiveVue.Test, only: [act: 3, act: 4, once: 5]

  setup %{conn: conn} do
    Repo.query!("""
    CREATE TABLE plans (id uuid PRIMARY KEY, name text, text text, share bigint, price decimal,
      starts_on date, at timestamp, stage text, kind text, open boolean, tags text[], meta jsonb,
      secret text)
    """)

    user = person()
    {:ok, view, _html} = live_isolated(conn, Screen, session: %{"actor" => user})
    {:ok, view: view, user: user}
  end

  defp plan(input), do: Ash.create!(Plan, input, authorize?: false)
  defp now(plan), do: Ash.get!(Plan, plan.id, authorize?: false)
  defp other(plan, input), do: Ash.update!(plan, input, authorize?: false)

  # what the page showed: each field with the values it takes for its own
  defp save(view, plan, input, was, act \\ :change),
    do: act(view, act, Map.put(input, :id, plan.id), %{"was" => was})

  describe "two people" do
    test "different fields: both changes stay", %{view: view} do
      plan = plan(%{name: "A", share: 40})
      other(plan, %{share: 55})
      assert %{ok: true} = save(view, plan, %{name: "B"}, %{name: ["A"]})
      assert %{name: "B", share: 55} = now(plan)
    end

    test "one field: the second is told, and which field", %{view: view} do
      plan = plan(%{name: "A", share: 40})
      other(plan, %{name: "theirs"})

      assert %{ok: false, code: "conflict", field: "name", error: error} =
               save(view, plan, %{share: 1, name: "mine"}, %{share: [40], name: ["A"]})

      assert error == "Someone else has changed it meanwhile."
      assert %{name: "theirs", share: 40} = now(plan)
    end

    test "the field is named as the page names it", %{view: view} do
      plan = plan(%{starts_on: ~D[2027-01-01]})
      other(plan, %{starts_on: ~D[2027-01-02]})

      assert %{code: "conflict", field: "startsOn"} =
               save(view, plan, %{startsOn: "2027-03-01"}, %{startsOn: ["2027-01-01"]})
    end

    test "both put the same: no conflict", %{view: view} do
      plan = plan(%{name: "A", share: 40})
      other(plan, %{name: "same", share: 55})

      assert %{ok: true} =
               save(view, plan, %{name: " same ", share: 55}, %{name: ["A"], share: [40]})
    end

    test "one replaces what the other wrote, having seen it", %{view: view} do
      plan = plan(%{name: "A"})
      other(plan, %{name: "theirs"})
      assert %{ok: true} = save(view, plan, %{name: "mine"}, %{name: ["theirs"]})
      assert %{name: "mine"} = now(plan)
    end

    test "the record is deleted while the form is open", %{view: view} do
      plan = plan(%{name: "A"})
      Ash.destroy!(plan, authorize?: false)
      assert %{ok: false, code: "gone"} = save(view, plan, %{name: "mine"}, %{name: ["A"]})
    end

    test "a call that says nothing of what it saw works as before", %{view: view} do
      plan = plan(%{name: "A"})
      other(plan, %{name: "theirs"})
      assert %{ok: true} = act(view, :change, %{id: plan.id, name: "mine"})
      assert %{name: "mine"} = now(plan)
    end
  end

  describe "one person is no other" do
    test "two saves in a row", %{view: view} do
      plan = plan(%{name: "A"})
      assert %{ok: true} = save(view, plan, %{name: "B"}, %{name: ["A"]})
      # sent before the first was answered: it may have been carried out or not
      assert %{ok: true} = save(view, plan, %{name: "C"}, %{name: ["A", "B"]})
      assert %{name: "C"} = now(plan)
    end

    test "a repeat of an act that is `once`: the first answer", %{view: view, user: user} do
      plan = plan(%{name: "A"})
      id = Ecto.UUID.generate()
      mark = %{"id" => id, "left" => 60_000, "who" => user.id}
      extra = %{"was" => %{name: ["A"]}, "once" => mark}
      assert %{ok: true} = act(view, :save, %{id: plan.id, name: "B"}, extra)
      assert %{ok: true} = act(view, :save, %{id: plan.id, name: "B"}, extra)

      # another changes it after that: the repeat neither writes nor refuses
      other(now(plan), %{name: "theirs"})
      assert %{ok: true} = act(view, :save, %{id: plan.id, name: "B"}, extra)
      assert %{name: "theirs"} = now(plan)
    end

    test "a refused `once`: the repeat gets the same words and field", %{view: view, user: user} do
      plan = plan(%{name: "A"})
      other(plan, %{name: "theirs"})
      mark = %{"id" => Ecto.UUID.generate(), "left" => 60_000, "who" => user.id}
      extra = %{"was" => %{name: ["A"]}, "once" => mark}
      first = act(view, :save, %{id: plan.id, name: "B"}, extra)
      assert %{code: "conflict", field: "name"} = first
      assert first == act(view, :save, %{id: plan.id, name: "B"}, extra)
    end
  end

  # {the field, its value, as the page has it, another's value, what is written over it}
  @values [
    {:name, nil, nil, "x", "new"},
    {:name, nil, "", "x", "new"},
    {:name, "A", "A", nil, "new"},
    {:text, "", "", "x", "new"},
    {:text, "", nil, "x", "new"},
    {:text, nil, "", "x", "new"},
    {:text, "  two\n", "  two\n", "two", "new"},
    {:share, 0, 0, 1, 2},
    {:share, nil, nil, 0, 2},
    {:share, nil, "", 0, 2},
    {:price, Decimal.new("1.50"), "1.50", Decimal.new("1.51"), "2"},
    {:price, Decimal.new("1.50"), "1.5", Decimal.new("1.51"), "2"},
    {:starts_on, ~D[2027-01-01], "2027-01-01", ~D[2027-01-02], "2027-02-01"},
    {:starts_on, ~D[2027-01-01], "2027-01-01", nil, "2027-02-01"},
    {:starts_on, nil, nil, ~D[2027-01-02], "2027-02-01"},
    {:at, ~U[2027-01-01 10:00:00.123456Z], "2027-01-01T10:00:00.123456Z",
     ~U[2027-01-01 10:00:00.123457Z], "2027-01-01T11:00:00Z"},
    {:stage, :draft, "draft", :open, "done"},
    {:stage, nil, nil, :open, "done"},
    {:stage, nil, "", :open, "done"},
    {:kind, :big, "big", nil, "small"},
    {:open, false, false, nil, true},
    {:open, nil, nil, false, true},
    {:tags, ["a", "b"], ["a", "b"], ["b", "a"], ["c"]},
    {:tags, nil, [], ["b"], ["c"]}
  ]

  describe "the value before" do
    for {{field, value, seen, _, _}, i} <- Enum.with_index(@values) do
      test "#{i}: #{field} #{inspect(value)}, on the page #{inspect(seen)}", %{view: view} do
        value(view, Enum.at(@values, unquote(i)))
      end
    end

    defp value(view, {field, value, seen, theirs, mine}) do
      key = Act.camel(field)
      plan = plan(%{field => value})
      assert %{ok: true} = save(view, plan, %{key => mine}, %{key => [seen]})

      plan = plan(%{field => theirs})

      assert %{code: "conflict", field: ^key} =
               save(view, plan, %{key => mine}, %{key => [seen]})

      assert Map.get(now(plan), field) == theirs
    end

    test "a text kept with its spaces, though the action trims it", %{view: view} do
      plan = plan(%{name: "A"})
      Repo.query!("UPDATE plans SET name = ' A '")
      assert %{ok: true} = save(view, plan, %{name: "B"}, %{name: [" A "]})
    end

    test "one that is no value of the field: refused, the log says why", %{view: view} do
      plan = plan(%{starts_on: ~D[2027-01-01]})

      log =
        capture_log(fn ->
          assert %{code: "no_act"} =
                   save(view, plan, %{startsOn: "2027-02-01"}, %{startsOn: ["1 January"]})
        end)

      assert log =~ "startsOn"
      assert log =~ "as the action takes it"
    end
  end

  describe "at the same moment" do
    @act %Act{name: :rename, resource: Raced, action: :update}

    setup do
      id = Ecto.UUID.generate()
      Real.query("INSERT INTO teams (id, name) VALUES ($1, 'A')", [Ecto.UUID.dump!(id)])

      on_exit(fn ->
        Real.query("DELETE FROM teams WHERE id = $1", [Ecto.UUID.dump!(id)])
        Real.query("DELETE FROM ash_once_marks WHERE owner = $1", [id])
      end)

      {:ok, id: id}
    end

    defp raced(id, input, was, add, once \\ nil) do
      act = %{@act | opts: [add: fn _ -> add end]}
      input = Map.put(input, "id", id)
      reply = Real.run(fn -> Act.run(act, input, %{current_user: %{id: id}}, once, was) end)
      select = "SELECT name, description FROM teams WHERE id = $1"
      %{rows: [row]} = Real.query(select, [Ecto.UUID.dump!(id)])
      {reply, row}
    end

    test "another writes after this one has read the record", %{id: id} do
      assert {%{code: "conflict", field: "name"}, ["theirs", nil]} =
               raced(id, %{"name" => "mine"}, %{"name" => ["A"]}, %{other: "theirs"})
    end

    test "the same in the transaction of `once`", %{id: id} do
      once = %{"id" => Ecto.UUID.generate(), "left" => 60_000, "who" => id}

      assert {%{code: "conflict", field: "name"}, ["theirs", nil]} =
               raced(id, %{"name" => "mine"}, %{"name" => ["A"]}, %{other: "theirs"}, once)
    end

    test "another writes another field", %{id: id} do
      add = %{other: "theirs", field: "description"}

      assert {%{ok: true}, ["mine", "theirs"]} =
               raced(id, %{"name" => "mine"}, %{"name" => ["A"]}, add)
    end

    test "both write the same", %{id: id} do
      assert {%{ok: true}, ["same", nil]} =
               raced(id, %{"name" => "same"}, %{"name" => ["A"]}, %{other: "same"})
    end

    test "of ten people with one field one gets through", %{id: id} do
      replies =
        1..10
        |> Task.async_stream(fn i ->
          {reply, _} = raced(id, %{"name" => "n#{i}"}, %{"name" => ["A"]}, %{})
          reply[:code]
        end)
        |> Enum.map(&elem(&1, 1))

      assert Enum.frequencies(replies) == %{nil => 1, "conflict" => 9}
    end
  end

  describe "what the page may ask" do
    test "a field that the person may not read is not compared: no guessing of it", %{view: view} do
      plan = plan(%{secret: "1234"})
      good = save(view, plan, %{secret: "x"}, %{secret: ["1234"]})
      assert %{ok: true} = good

      assert good ==
               save(view, plan(%{secret: "1234"}) |> Map.put(:id, plan.id), %{secret: "y"}, %{
                 secret: ["no"]
               })
    end

    test "an argument, a map, an unknown name, a field not sent: refused, the screen lives", %{
      view: view
    } do
      plan = plan(%{name: "A"})

      for {act, input, was} <- [
            {:save, %{comment: "x"}, %{comment: ["y"]}},
            {:save, %{meta: %{}}, %{meta: [nil]}},
            {:change, %{name: "x"}, %{nope: ["y"]}},
            {:change, %{name: "x"}, %{share: [1]}},
            {:change, %{name: "x"}, %{name: "A"}},
            {:change, %{name: "x"}, %{name: [%{"a" => 1}]}},
            {:change, %{name: "x"}, %{name: []}},
            {:change, %{name: "x"}, "name"},
            {:change, %{name: "x"}, ["name"]},
            {:by_hand, %{name: "x"}, %{name: ["A"]}},
            {:delete, %{}, %{name: ["A"]}}
          ] do
        capture_log(fn ->
          assert %{ok: false, code: "no_act"} = save(view, plan, input, was, act)
        end)
      end

      assert %{name: "A"} = now(plan)
      assert %{ok: true} = save(view, plan, %{name: "x"}, %{name: ["A"]})
    end
  end

  test "the client names the fields that are compared, an argument and a map are none of them" do
    {_name, text} = Gen.file(Screen)
    line = fn from -> text |> String.split("\n") |> Enum.filter(&(&1 =~ from)) end

    assert [types, spec] = line.("  save: {")
    assert types =~ ~s(fields: "name" | "text" | "share" | "startsOn" | "stage")
    assert spec =~ ~s(fields: ["name","text","share","startsOn","stage"])
    refute types =~ ~s("comment")
    refute types =~ ~s("meta")

    # nothing holds the condition there: the action writes by itself, or there is no record yet
    for act <- ~w(by_hand create delete),
        line <- line.("  #{act}: {"),
        do: refute(line =~ "fields:")
  end

  test "the test helper still calls an act that is `once`", %{view: view, user: user} do
    plan = plan(%{name: "A"})

    assert %{ok: true} =
             once(view, user.id, Ecto.UUID.generate(), :save, %{id: plan.id, name: "B"})
  end
end
