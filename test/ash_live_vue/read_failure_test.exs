defmodule AshLiveVue.ReadFailureTest do
  @moduledoc "Reading an open screen again when the database does not keep up, or is away."
  use Demo.Case, async: false

  defmodule Loader do
    @moduledoc false
    import Phoenix.Component, only: [assign: 2]

    # what the reading does now is told from outside, as the state of a database is
    def names(%{test: test, mode: mode}) do
      send(test, {:read, self()})

      case Agent.get(mode, & &1) do
        :ok ->
          {:ok, all()}

        {:slow, ms} ->
          names = all()
          Process.sleep(ms)
          {:ok, names}

        :held ->
          receive do: (:go -> {:ok, all()})

        {:away, repo, how} ->
          Demo.Repo.put_dynamic_repo(repo)

          try do
            if how == :raised,
              do: Ash.read!(Team, authorize?: false),
              else: Ash.read(Team, authorize?: false)
          after
            Demo.Repo.put_dynamic_repo(Demo.Repo)
          end

        {:error, error} ->
          {:error, error}

        {:raise, error} ->
          raise error
      end
    end

    defp all, do: Team |> Ash.read!(authorize?: false) |> Enum.map(&to_string(&1.name))

    def assigns(socket, %{"user" => id, "test" => test, "mode" => mode}) do
      assign(socket,
        current_user: Ash.get!(Person, id, authorize?: false),
        test: :erlang.list_to_pid(test),
        mode: :erlang.list_to_pid(mode)
      )
    end
  end

  defmodule Screen do
    @moduledoc false
    use Phoenix.LiveView
    use AshLiveVue

    state :page, 0
    data :names, &Loader.names/1, on: [Team, :page]
    act :rename, Team, :update
    act :later, Team, :update, async: true

    def mount(_, session, socket) do
      socket = Loader.assigns(socket, session)

      {:ok,
       if(session["task"],
         do: Demo.Load.connected(socket, [names: []], &AshLiveVue.load/1),
         else: AshLiveVue.load(socket)
       )}
    end

    def render(assigns), do: ~H"<p>{inspect(@names)} page={@page} {inspect(@flash)}</p>"
  end

  defmodule Follower do
    @moduledoc false
    use Phoenix.LiveView
    use AshLiveVue

    defmodule Runner do
      @behaviour AshLiveVue.Run
      def event(_), do: nil
      def release(_), do: :ok
    end

    data :names, &Loader.names/1, on: [Team]
    run :of_names, &__MODULE__.start/2, on: [Team], runner: Runner

    def mount(_, session, socket),
      do: {:ok, socket |> Loader.assigns(session) |> AshLiveVue.load()}

    def render(assigns), do: ~H"<p>{inspect(@names)} run={inspect(@of_names)}</p>"

    def start(%{names: names, test: test}, :all) do
      send(test, {:started, names})
      [{:a, {:done, names}, nil}]
    end
  end

  defmodule Later do
    @moduledoc false
    use Phoenix.LiveView
    use AshLiveVue

    data :names, &Loader.names/1, on: [Team], async: true, loading: &__MODULE__.wait/1

    def mount(_, session, socket),
      do: {:ok, socket |> Loader.assigns(session) |> AshLiveVue.load()}

    def render(assigns), do: ~H"<p>{inspect(@names)} {inspect(@flash)}</p>"
    def wait(_), do: "wait"
  end

  import AshLiveVue.Test, only: [act: 3, set: 2]
  import ExUnit.CaptureLog

  setup do
    # what the log says once a minute, it may say again in each test
    AshLiveVue.Outage.forget()
    mode = start_supervised!({Agent, fn -> :ok end})
    {:ok, mode: mode, admin: person(admin: true), team: team(unique("before"))}
  end

  # a pool whose database is not there, as Ash and Postgrex tell of it
  defp away(how \\ :returned) do
    options = [
      name: nil,
      pool: DBConnection.ConnectionPool,
      url: "ecto://postgres:postgres@localhost:1/nothing",
      pool_size: 1,
      queue_target: 5,
      queue_interval: 5,
      log: false
    ]

    {:away, start_supervised!({Demo.Repo, options}, id: :away), how}
  end

  defp set_mode(%{mode: mode}, now), do: Agent.update(mode, fn _ -> now end)

  defp open(context, screen \\ Screen, more \\ %{}) do
    session =
      Map.merge(more, %{
        "user" => context.admin.id,
        "test" => :erlang.pid_to_list(self()),
        "mode" => :erlang.pid_to_list(context.mode)
      })

    {:ok, view, _} = live_isolated(context.conn, screen, session: session)
    if screen == Later or more["task"], do: render_async(view, 5_000)
    assert shows?(view, context.team.name)
    reads()
    view
  end

  defp rename(team, name),
    do: team |> Ash.Changeset.for_update(:update, %{name: name}) |> Ash.update!(authorize?: false)

  # how many times the data was read since the last look
  defp reads(n \\ 0) do
    receive do
      {:read, _pid} -> reads(n + 1)
    after
      0 -> n
    end
  end

  defp shows?(view, text), do: render(view) =~ text

  defp wait_until(fun, ms \\ 5_000) do
    cond do
      fun.() -> true
      ms <= 0 -> false
      true -> Process.sleep(20) && wait_until(fun, ms - 20)
    end
  end

  defp config(key, value) do
    before = Application.get_env(:ash_live_vue, key)
    Application.put_env(:ash_live_vue, key, value)
    on_exit(fn -> Application.put_env(:ash_live_vue, key, before) end)
  end

  # the screen is gone, and with it what it showed
  defp dies(view, fun) do
    Process.flag(:trap_exit, true)
    ref = Process.monitor(view.pid)

    capture_log(fn ->
      fun.()
      assert_receive {:DOWN, ^ref, _, _, reason} when reason != :noproc, 3_000
    end)
  end

  describe "the database is away" do
    for how <- [:returned, :raised], screen <- [Screen, Later] do
      test "#{inspect(screen)}, the error is #{how}: the old data stays, the new comes by itself",
           context do
        view = open(context, unquote(screen))
        set_mode(context, away(unquote(how)))
        now = unique("after")

        capture_log(fn ->
          rename(context.team, now)
          assert_receive {:read, _}, 2_000
          Process.sleep(300)
          assert Process.alive?(view.pid)
          assert shows?(view, context.team.name)
          refute render(view) =~ "went wrong"

          set_mode(context, :ok)
          assert wait_until(fn -> shows?(view, now) end)
        end)
      end
    end

    test "a screen that was loaded in a task", context do
      view = open(context, Screen, %{"task" => true})
      set_mode(context, away())
      now = unique("after")

      capture_log(fn ->
        rename(context.team, now)
        assert_receive {:read, _}, 2_000
        Process.sleep(200)
        assert shows?(view, context.team.name)
        set_mode(context, :ok)
        assert wait_until(fn -> shows?(view, now) end)
      end)
    end

    test "a value the page set: the screen stays and reads for it later", context do
      view = open(context)
      set_mode(context, away())

      capture_log(fn ->
        assert %{ok: true} = set(view, %{page: 1})
        assert render(view) =~ "page=1"
        rename(context.team, "fresh")
        set_mode(context, :ok)
        assert wait_until(fn -> shows?(view, "fresh") end)
      end)
    end

    test "the pauses grow", context do
      view = open(context)
      set_mode(context, away())

      capture_log(fn ->
        rename(context.team, unique("after"))
        Process.sleep(4_000)
        assert reads() in 3..5
        assert Process.alive?(view.pid)
      end)
    end

    test "many screens: one line of the log, with the reason", context do
      views = for _ <- 1..20, do: open(context)
      set_mode(context, away())

      log =
        capture_log(fn ->
          rename(context.team, unique("after"))
          for _ <- views, do: assert_receive({:read, _}, 5_000)
          Process.sleep(100)
          assert Enum.all?(views, &Process.alive?(&1.pid))
        end)

      assert [_, _] = String.split(log, "could not be read again")
      assert log =~ "data :names of #{inspect(Screen)}"
      assert log =~ "DBConnection.ConnectionError"
    end

    test "the first opening is an error, as ever", context do
      Process.flag(:trap_exit, true)
      set_mode(context, away())
      assert_raise Ash.Error.Unknown, ~r/ConnectionError/, fn -> open(context) end
    end
  end

  describe "an act whose data cannot be read" do
    for how <- [:returned, :raised] do
      test "the act has succeeded, the data comes later: #{how}", context do
        view = open(context)
        set_mode(context, away(unquote(how)))
        now = unique("mine")

        capture_log(fn ->
          assert %{ok: true} = act(view, :rename, %{id: context.team.id, name: now})
          assert shows?(view, context.team.name)
          set_mode(context, :ok)
          assert wait_until(fn -> shows?(view, now) end)
        end)
      end
    end

    test "an async act too", context do
      view = open(context)
      set_mode(context, away())

      capture_log(fn ->
        input = %{"id" => context.team.id, "name" => unique("mine")}
        render_hook(view, "ash", %{"act" => "later", "id" => "1", "input" => input})
        assert_push_event(view, "ash:done", %{id: "1", reply: %{ok: true}}, 3_000)
        assert Process.alive?(view.pid)
      end)
    end

    test "a mistake in the code: the act is answered first, then the screen fails", context do
      view = open(context)
      set_mode(context, {:raise, ArgumentError.exception("a mistake")})

      log =
        dies(view, fn ->
          assert %{ok: true} = act(view, :rename, %{id: context.team.id, name: unique("mine")})
        end)

      assert log =~ "a mistake"
    end
  end

  describe "not an outage" do
    for screen <- [Screen, Later], how <- [:error, :raise] do
      test "the right to read is taken away, #{inspect(screen)} #{how}: the old data goes",
           context do
        view = open(context, unquote(screen))
        set_mode(context, {unquote(how), Ash.Error.Forbidden.exception(errors: [])})
        dies(view, fn -> rename(context.team, unique("secret")) end)
        assert reads() == 1
      end
    end

    test "a mistake in the code is not hidden", context do
      view = open(context)
      set_mode(context, {:raise, ArgumentError.exception("a mistake")})
      assert dies(view, fn -> rename(context.team, unique("after")) end) =~ "a mistake"
      assert reads() == 1
    end
  end

  describe "read_failed" do
    def told(socket, error) do
      send(socket.assigns.test, {:told, error})
      Phoenix.LiveView.put_flash(socket, :error, "told")
    end

    test "gets the socket and the error, once for an outage", context do
      config(:read_failed, {__MODULE__, :told})
      view = open(context)
      set_mode(context, away())
      now = unique("after")

      capture_log(fn ->
        rename(context.team, now)
        assert_receive {:told, %Ash.Error.Unknown{}}, 2_000
        assert render(view) =~ "told"
        Process.sleep(1_500)
        refute_received {:told, _}
        set_mode(context, :ok)
        assert wait_until(fn -> shows?(view, now) end)
      end)
    end

    test "a refusal is told too, the screen is the application's", context do
      config(:read_failed, {__MODULE__, :told})
      view = open(context)
      set_mode(context, {:error, Ash.Error.Forbidden.exception(errors: [])})
      rename(context.team, unique("after"))
      assert_receive {:told, %Ash.Error.Forbidden{}}, 2_000
      assert render(view) =~ "told"
    end

    test "the first opening", context do
      config(:read_failed, {__MODULE__, :told})
      set_mode(context, {:error, Ash.Error.Forbidden.exception(errors: [])})

      # nothing is assigned: that is for the application to do
      assert_raise KeyError, fn -> open(context) end
      assert_received {:told, %Ash.Error.Forbidden{}}
    end
  end

  describe "many changes" do
    for screen <- [Screen, Later] do
      test "#{inspect(screen)}: few readings, the last change is seen", context do
        view = open(context, unquote(screen))
        set_mode(context, {:slow, 100})

        last =
          Enum.reduce(1..40, context.team, fn i, team ->
            Process.sleep(25)
            rename(team, "change #{i} of #{context.team.id}")
          end)

        assert wait_until(fn -> shows?(view, last.name) end)
        # a second of changes: a reading takes 100 ms, the pause after it three times as long
        assert reads() in 2..5
      end
    end
  end

  describe "the share of the pool" do
    test "no more than `reads` at once, everybody gets the change", context do
      config(:reads, 2)
      views = for _ <- 1..8, do: open(context)
      set_mode(context, :held)
      now = unique("after")
      rename(context.team, now)

      for _ <- 1..4 do
        assert_receive {:read, one}, 3_000
        assert_receive {:read, two}, 3_000
        refute_receive {:read, _}, 250
        send(one, :go)
        send(two, :go)
      end

      assert wait_until(fn -> Enum.all?(views, &shows?(&1, now)) end)
    end

    test "a run that takes the data with it starts after the data was read", context do
      config(:reads, 1)
      views = for _ <- 1..3, do: open(context, Follower)
      for _ <- views, do: assert_received({:started, _})
      set_mode(context, {:slow, 100})
      now = unique("after")
      rename(context.team, now)

      for _ <- views do
        assert_receive {:started, names}, 3_000
        assert now in names
      end
    end

    test "an act and an opening do not wait for it", context do
      config(:reads, 1)
      other = open(context)
      mine = open(context)
      set_mode(context, :held)
      rename(context.team, unique("after"))
      assert_receive {:read, busy}, 2_000
      set_mode(context, :ok)
      waiting = if busy == other.pid, do: mine, else: other

      now = unique("mine")
      assert %{ok: true} = act(waiting, :rename, %{id: context.team.id, name: now})
      assert shows?(waiting, now)
      assert context |> Map.put(:team, %{name: now}) |> open() |> shows?(now)
      send(busy, :go)
    end
  end
end
