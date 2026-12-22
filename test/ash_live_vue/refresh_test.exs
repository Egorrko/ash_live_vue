defmodule AshLiveVue.RefreshTest do
  @moduledoc "Reading again: a change reaches the open screen, and is read once."
  use Demo.Case, async: false

  defmodule Slow do
    @moduledoc false
    use Phoenix.LiveView
    use AshLiveVue

    data :names, &__MODULE__.names/1, on: [Team]
    act :rename, Team, :update, async: true

    # the teams are read, then comes the second, slow part of the load
    def mount(_, %{"user" => id, "test" => test, "slow" => slow}, socket) do
      user = Ash.get!(Person, id, authorize?: false)
      test = :erlang.list_to_pid(test)

      {:ok,
       socket
       |> assign(current_user: user, test: test)
       |> Demo.Load.connected([names: []], fn socket ->
         socket = AshLiveVue.load(socket)

         if slow do
           send(test, {:read, self()})
           receive do: (:go -> :ok)
         end

         socket
       end)}
    end

    def render(assigns), do: ~H"<p>{inspect(@names)}</p>"

    def names(%{test: test}) do
      send(test, :names_read)
      Team |> Ash.read!(authorize?: false) |> Enum.map(&to_string(&1.name))
    end
  end

  defp session(user, slow),
    do: %{"user" => user.id, "test" => :erlang.pid_to_list(self()), "slow" => slow}

  defp rename(team, name),
    do: team |> Ash.Changeset.for_update(:update, %{name: name}) |> Ash.update!(authorize?: false)

  defp drained(views) do
    Process.sleep(400)
    Enum.each(views, &render/1)
  end

  test "a change while the screen loads is not lost", %{conn: conn} do
    team = team(unique("before"))

    {:ok, view, _} =
      live_isolated(conn, Slow, session: session(person(), true))

    assert_receive {:read, task}, 5_000

    now = unique("after")
    rename(team, now)
    Process.sleep(200)
    send(task, :go)
    render_async(view, 5_000)
    Process.sleep(200)
    assert render(view) =~ now
  end

  test "an async act reads the data once", %{conn: conn} do
    admin = person(admin: true)
    team = team(unique("one"))

    {:ok, view, _} =
      live_isolated(conn, Slow, session: session(admin, false))

    render_async(view, 5_000)
    flush()

    render_hook(view, "ash", %{
      "act" => "rename",
      "id" => "1",
      "input" => %{"id" => team.id, "name" => unique("two")}
    })

    render_async(view, 5_000)
    drained([view])
    assert flush() == 1
  end

  defp flush(n \\ 0) do
    receive do
      :names_read -> flush(n + 1)
    after
      0 -> n
    end
  end

  # a subscriber in another process: broadcast_from skips the sender
  defp hear(resource) do
    test = self()

    pid =
      spawn_link(fn ->
        Phoenix.PubSub.subscribe(Demo.PubSub, "ash_live_vue:#{inspect(resource)}")
        send(test, :listening)
        relay(test)
      end)

    assert_receive :listening
    pid
  end

  defp relay(test) do
    receive do
      message -> send(test, message)
    end

    relay(test)
  end

  test "Ash.transact: notified after it ends, not at all on a rollback" do
    hear(Team)

    Ash.transact([Team], fn ->
      team(unique("rolled"))
      refute_receive {:ash_live_vue, :changed, _}, 50
      {:error, "no"}
    end)

    refute_receive {:ash_live_vue, :changed, _}, 50

    Ash.transact([Team], fn ->
      team(unique("kept"))
      refute_receive {:ash_live_vue, :changed, _}, 50
      {:ok, 1}
    end)

    assert_receive {:ash_live_vue, :changed, _}
  end
end
