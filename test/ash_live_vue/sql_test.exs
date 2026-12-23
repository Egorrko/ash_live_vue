defmodule AshLiveVue.SqlTest do
  @moduledoc "An action that writes by SQL: the rights, the types and the page stay, and the screens hear of it."
  use Demo.Case, async: false

  alias AshLiveVue.Test, as: Page

  defmodule Bulk do
    use Ash.Resource, domain: Demo.Loose, authorizers: [Ash.Policy.Authorizer]

    actions do
      action :rename_all, :integer do
        argument :name, :string, allow_nil?: false
        argument :ids, {:array, :uuid}, allow_nil?: false
        argument :tell, :boolean, default: true

        run fn %{arguments: %{name: name, ids: ids, tell: tell}}, _ ->
          sql = "UPDATE teams SET name = $1 WHERE id = ANY($2)"
          %{num_rows: rows} = Repo.query!(sql, [name, Enum.map(ids, &Ecto.UUID.dump!/1)])
          if tell, do: for(id <- ids, do: AshLiveVue.changed(Team, id: id))
          {:ok, rows}
        end
      end
    end

    policies do
      policy always(), do: authorize_if(actor_present())
    end
  end

  defmodule Names do
    use Phoenix.LiveView
    use AshLiveVue

    data :names, &__MODULE__.names/1, on: [Team]
    data :first, &__MODULE__.first/1, on: [{Team, id: & &1.first_id}]
    act :rename, Bulk, :rename_all
    act :rename_once, Bulk, :rename_all, once: true

    def mount(_, %{"user" => id, "first" => first, "test" => test}, socket) do
      user = id && Ash.get!(Person, id, authorize?: false)
      test = :erlang.list_to_pid(test)

      {:ok,
       socket |> assign(current_user: user, first_id: first, test: test) |> AshLiveVue.load()}
    end

    def render(assigns), do: ~H"<p>{inspect(@names)}</p><b>{@first}</b>"

    def names(_), do: Team |> Ash.read!(authorize?: false) |> Enum.map(&to_string(&1.name))

    def first(%{first_id: id, test: test}) do
      send(test, {:first_read, self()})
      to_string(Ash.get!(Team, id, authorize?: false).name)
    end
  end

  setup %{conn: conn} do
    [one, two] = [team(unique("one")), team(unique("two"))]

    open = fn user ->
      session = %{
        "user" => user && user.id,
        "first" => one.id,
        "test" => :erlang.pid_to_list(self())
      }

      {:ok, view, _} = live_isolated(conn, Names, session: session)
      view
    end

    %{one: one, two: two, open: open, user: person()}
  end

  defp heard?(view, name, left \\ 40) do
    cond do
      render(view) =~ name -> true
      left == 0 -> false
      true -> Process.sleep(25) && heard?(view, name, left - 1)
    end
  end

  defp call(view, :rename, _user, input), do: Page.act(view, :rename, input)

  defp call(view, :rename_once, user, input),
    do: Page.once(view, user.id, Ash.UUID.generate(), :rename_once, input)

  for name <- [:rename, :rename_once] do
    test "#{name}: the screen that acts and the others show it", ctx do
      [mine, other] = [ctx.open.(ctx.user), ctx.open.(person())]
      now = unique("now")
      input = %{name: now, ids: [ctx.one.id, ctx.two.id]}

      assert %{ok: true, data: 2} = call(mine, unquote(name), ctx.user, input)
      assert render(mine) =~ now
      assert heard?(other, now)
    end
  end

  test "without a word nobody hears it", ctx do
    view = ctx.open.(ctx.user)
    now = unique("now")
    Page.act(view, :rename, %{name: now, ids: [ctx.one.id], tell: false})
    refute heard?(view, now, 8)
  end

  test "who may not is refused before the SQL", ctx do
    assert %{ok: false, code: "forbidden"} =
             Page.act(ctx.open.(nil), :rename, %{name: "x", ids: [ctx.one.id]})
  end

  test "outside of an act; the ids leave the others in peace", ctx do
    %{pid: pid} = view = ctx.open.(ctx.user)
    now = unique("now")
    Repo.query!("UPDATE teams SET name = $1", [now])
    flush()
    AshLiveVue.changed(Team, id: ctx.two.id)
    assert heard?(view, now)
    refute_received {:first_read, ^pid}

    # an id that is not told may be that of any
    AshLiveVue.changed(Team)
    assert_receive {:first_read, ^pid}, 1_000
  end

  test "a name that no change tells", _ctx do
    assert_raise ArgumentError, ~r/:color.*id/s, fn -> AshLiveVue.changed(Team, color: 1) end
  end

  defp flush do
    receive do
      {:first_read, _} -> flush()
    after
      0 -> :ok
    end
  end
end
