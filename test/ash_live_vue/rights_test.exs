defmodule AshLiveVue.RightsTest do
  @moduledoc "What the page asks for is checked for the one who asks."
  use Demo.Case, async: true

  import ExUnit.CaptureLog

  alias AshLiveVue.Act

  defmodule Domain do
    use Ash.Domain, validate_config_inclusion?: false

    resources do
      allow_unregistered? true
    end
  end

  defmodule NoAuthorizer do
    use Ash.Resource, domain: Domain, data_layer: Ash.DataLayer.Ets

    actions do
      defaults [:read, create: [:name]]
    end

    attributes do
      uuid_primary_key :id
      attribute :name, :string, public?: true
      attribute :secret, :string, public?: false
    end
  end

  defmodule NoPolicy do
    use Ash.Resource,
      domain: Domain,
      data_layer: Ash.DataLayer.Ets,
      authorizers: [Ash.Policy.Authorizer]

    actions do
      defaults [:read]

      create :create do
        accept [:name, :secret]
        argument :inner, :string, public?: false
      end
    end

    policies do
      policy action_type(:read) do
        authorize_if always()
      end
    end

    attributes do
      uuid_primary_key :id
      attribute :name, :string, public?: true
      attribute :secret, :string, public?: false
    end
  end

  defmodule Screen do
    use Phoenix.LiveView
    use AshLiveVue

    data :teams, &__MODULE__.teams/1, on: [Team]
    act :create_team, Team, :create
    act :rename_team, Team, :update

    def mount(_, %{"person" => id}, socket) do
      person = Ash.get!(Person, id, authorize?: false)
      {:ok, socket |> assign(current_user: person) |> AshLiveVue.load()}
    end

    def teams(%{current_user: person}),
      do: Team |> Ash.read!(actor: person) |> Enum.map(& &1.name)

    def render(assigns), do: ~H"<p>{inspect(@teams)}</p>"
  end

  import AshLiveVue.Test, only: [act: 3]

  defp open(conn, person) do
    {:ok, view, _} = live_isolated(conn, Screen, session: %{"person" => person.id})
    view
  end

  test "an action without a policy under an authorizer: refused" do
    act = %Act{name: :c, resource: NoPolicy, action: :create}
    assert %{ok: false, code: "forbidden"} = Act.run(act, %{"name" => "x"}, %{current_user: nil})
    assert %{ok: false} = Act.run(act, %{"name" => "x"}, %{current_user: %{id: "1"}})
  end

  test "hidden fields and public?: false arguments are not accepted from the page" do
    act = %Act{name: :c, resource: NoPolicy, action: :create}

    for key <- ~w(secret inner id currentUser actor authorize? __struct__) do
      log =
        capture_log(fn ->
          assert %{ok: false, code: "no_act", error: text} =
                   Act.run(act, %{"name" => "x", key => "1"}, %{current_user: nil})

          # the person is not told the names of the server
          refute text =~ key
        end)

      assert log =~ ~s(the page sends "#{key}" to act :c)
    end
  end

  test "the default words of a wrong input: the rule, not the field, not what was written" do
    for kind <- [Ash.Error.Changes.InvalidAttribute, Ash.Error.Changes.InvalidArgument] do
      error =
        kind.exception(
          field: :title,
          message: "length must be less than or equal to %{max}",
          vars: [max: 80],
          value: "secret"
        )

      assert Act.words(error, "no") == "length must be less than or equal to 80"
    end
  end

  test "`actor:` names who calls when it is not the signed-in user" do
    act = %Act{name: :c, resource: Team, action: :create, opts: [actor: & &1.asks]}
    input = %{"name" => unique("asked")}
    admin = person(admin: true)

    assert %{ok: true} = Act.run(act, input, %{current_user: nil, asks: admin})
    # the signed-in one does not stand in for a missing one
    input = %{"name" => unique("nobody")}

    assert %{ok: false, code: "forbidden"} =
             Act.run(act, input, %{current_user: admin, asks: nil})
  end

  test "a resource with no authorizer at all: a compile error" do
    act = %Act{name: :c, resource: NoAuthorizer, action: :create}
    assert [%{title: title}] = AshLiveVue.Check.act(act)
    assert title =~ "no authorizer"
  end

  test "an act by the rights of the person, seen on their screen at once", %{conn: conn} do
    [mine, refused] = [unique("mine"), unique("refused")]
    admin = open(conn, person(admin: true))
    assert %{ok: true} = act(admin, :create_team, %{name: mine})
    assert render(admin) =~ mine

    other = open(conn, person())
    assert %{ok: false, code: "forbidden"} = act(other, :create_team, %{name: refused})
    assert count(refused) == 0
  end

  test "an undeclared act and internal arguments: refused", %{conn: conn} do
    view = open(conn, person(admin: true))
    team = team(unique("kept"))
    assert %{ok: false} = act(view, :destroy_team, %{id: team.id})
    assert %{ok: false} = act(view, :rename_team, %{id: team.id, name: "x", actor: "root"})
    assert count(team.name) == 1
  end

  test "an id as a map does not turn into a search by another field", %{conn: conn} do
    view = open(conn, person(admin: true))
    team = team(unique("kept"))
    assert %{ok: false} = act(view, :rename_team, %{id: %{name: team.name}, name: "taken"})
    assert count(team.name) == 1
  end
end
