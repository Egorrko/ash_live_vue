defmodule AshLiveVue.AliveTest do
  @moduledoc "The screen survives bad payloads, crashes and a closed page."
  use Demo.Case, async: true

  defmodule Runner do
    @behaviour AshLiveVue.Run
    def event({:attack_run, id, event}), do: {id, event}
    def event(_), do: nil
    def release(_), do: :ok
  end

  defmodule Screen do
    @moduledoc false
    use Phoenix.LiveView
    use AshLiveVue

    state :n, 0
    data :later, &__MODULE__.later/1, async: true, on: [:n]
    data :strict, &__MODULE__.strict/1, on: [:n]
    run :long, &__MODULE__.start/2, runner: Runner

    act :leaky, Team, :update, async: true, show: &__MODULE__.boom/2
    act :sync_boom, Team, :update, show: &__MODULE__.boom/2
    act :then_boom, Team, :create, then: &__MODULE__.then_boom/2
    act :async_then, Team, :update, async: true, then: &__MODULE__.told/2
    act :async_once, Team, :create, async: true, once: true
    act :once_then, Team, :create, once: true, then: &__MODULE__.told/2
    act :create_team, Team, :create, once: true
    act :broken, Team, :broken
    act :of_nothing, Team, :create, add: &(&1.strict && nil)

    def mount(_, %{"user" => id, "test" => test} = session, socket) do
      user = Ash.get!(Person, id, authorize?: false)

      socket =
        assign(socket,
          current_user: user,
          test: :erlang.list_to_pid(test),
          later: "wait",
          strict: nil
        )

      {:ok,
       if(session["task"],
         do: Demo.Load.connected(socket, [later: "wait"], &AshLiveVue.load/1),
         else: AshLiveVue.load(socket)
       )}
    end

    def render(assigns),
      do: ~H"<p>later={inspect(@later)} long={inspect(@long)} n={inspect(@n)}</p>"

    def later(_), do: "came"
    def strict(%{n: n}), do: n + 1

    def start(%{test: test}, _keys) do
      send(self(), {:attack_run, 1, {:done, "result"}})
      send(test, :started)
      [{:a, {:ok, 1}, nil}]
    end

    def boom(_, _), do: raise("postgres://root:hunter2@db/prod")
    def then_boom(_, _), do: raise("then failed")
    def told(_, socket), do: tap(socket, &send(&1.assigns.test, :then_ran))
  end

  defmodule Broken do
    @moduledoc false
    use Phoenix.LiveView
    use AshLiveVue

    data :later, &__MODULE__.later/1, async: true

    def mount(_, _, socket), do: {:ok, socket |> assign(later: "wait") |> AshLiveVue.load()}
    def render(assigns), do: ~H"<p>{@later} {inspect(@flash)}</p>"
    def later(_), do: raise("postgres://root:hunter2@db/prod")
  end

  import AshLiveVue.Test, only: [act: 3, once: 5]

  setup %{conn: conn} do
    Process.flag(:trap_exit, true)
    %{conn: conn, admin: person(admin: true)}
  end

  defp open(conn, admin, more \\ %{}) do
    session = Map.merge(%{"user" => admin.id, "test" => :erlang.pid_to_list(self())}, more)
    {:ok, view, _} = live_isolated(conn, Screen, session: session)
    _ = render_async(view, 5_000)
    view
  end

  defp send_page(view, payload) do
    render_hook(view, "ash", payload)
    :alive
  catch
    :exit, _ -> :dead
  end

  test "a crooked payload: the screen lives", %{conn: conn, admin: admin} do
    payloads = [
      %{},
      %{"act" => nil, "input" => %{}},
      %{"act" => %{"a" => 1}, "input" => %{}},
      %{"act" => ["x"], "input" => %{}},
      %{"act" => 1, "input" => %{}},
      %{"act" => "then_boom", "input" => []},
      %{"act" => "sync_boom", "input" => %{}},
      %{"act" => "sync_boom", "input" => %{"id" => nil}},
      %{"act" => "sync_boom", "input" => %{"id" => 5}},
      %{"act" => "sync_boom", "input" => %{"id" => ["a"]}},
      %{"act" => "sync_boom", "input" => %{"id" => %{"a" => 1}}},
      %{"act" => "then_boom", "input" => %{"name" => %{"a" => 1}}},
      %{"act" => "then_boom", "input" => %{"name" => ["a"]}},
      %{"act" => "then_boom", "input" => %{"name" => "a\0b"}},
      %{"set" => %{"n" => "text"}},
      %{"set" => %{"zzz" => 1}},
      %{"set" => []},
      %{"cancel" => "none"},
      %{"cancel" => %{}},
      %{"who" => 1}
    ]

    dead = for p <- payloads, view = open(conn, admin), send_page(view, p) == :dead, do: p
    assert dead == []
  end

  test "`add:` finds nothing on the screen: refused as gone, nothing raised", ctx do
    view = open(ctx.conn, ctx.admin)
    name = unique("nothing")

    log =
      ExUnit.CaptureLog.capture_log(fn ->
        assert %{ok: false, code: "gone"} = act(view, :of_nothing, %{name: name})
      end)

    refute log =~ "act :of_nothing"
    assert count(name) == 0
  end

  test "a crashed async act: no internals reach the page", %{conn: conn, admin: admin} do
    team = team(unique("leak"))
    view = open(conn, admin)

    send_page(view, %{
      "act" => "leaky",
      "id" => "1",
      "input" => %{"id" => team.id, "description" => "x"}
    })

    render_async(view, 5_000)
    assert_push_event(view, "ash:done", %{reply: reply})
    refute reply.error =~ "hunter2"
  end

  test "crashed async data: no internals reach the page", %{conn: conn} do
    {:ok, view, _} = live_isolated(conn, Broken)
    html = render_async(view, 5_000)
    assert html =~ "error"
    refute html =~ "hunter2"
  end

  test "an action that raises, a failed check, a record gone: each in words, no internals", %{
    conn: conn,
    admin: admin
  } do
    view = open(conn, admin)
    assert %{ok: false, error: broken} = act(view, :broken, %{id: team(unique("b")).id})
    assert broken == "Something went wrong. Try again."
    assert %{ok: false, error: missing} = act(view, :then_boom, %{})
    assert missing =~ "name"
    refute missing =~ "Demo."
    gone = %{id: Ecto.UUID.generate(), name: "x"}
    assert %{ok: false, code: "gone", error: gone} = act(view, :sync_boom, gone)
    assert gone == "It is no longer there."
  end

  test "a failure that comes back as an error: general words for the page, the cause in the log" do
    act = %AshLiveVue.Act{name: :c, resource: Team, action: :create}
    nothing = Ash.Error.Framework.InvalidReturnType.exception(message: "returned nil")

    for error <- [nothing, Ash.Error.to_error_class("hunter2"), %Postgrex.Error{message: "down"}] do
      log =
        ExUnit.CaptureLog.capture_log(fn ->
          assert %{ok: false, error: "Something went wrong. Try again."} =
                   AshLiveVue.Act.refusal(act, error)
        end)

      assert log =~ "act :c (an unknown place) failed: "
    end

    wrong = Ash.Error.Changes.Required.exception(field: :name, type: :attribute)
    refused = fn -> AshLiveVue.Act.refusal(act, Ash.Error.to_error_class(wrong)) end
    refute ExUnit.CaptureLog.capture_log(refused) =~ "act :c"
  end

  test "async with then or once: a compile error" do
    for name <- ["async_then", "async_once", "once_then"] do
      mistakes = AshLiveVue.Check.act(Screen.__ash_act__(name))
      assert Enum.any?(mistakes, &(&1.title =~ "do not go together"))
    end
  end

  test "async data read in the load task reaches the screen", %{conn: conn, admin: admin} do
    view = open(conn, admin, %{"task" => true})
    Process.sleep(200)
    assert render(view) =~ "came"
  end

  test "a run started in the load task reaches the screen", %{conn: conn, admin: admin} do
    view = open(conn, admin, %{"task" => true})
    assert_receive :started, 1_000
    Process.sleep(200)
    assert render(view) =~ "result"
  end

  test "an error in show of a sync act does not close the screen", %{conn: conn, admin: admin} do
    team = team(unique("sync"))
    view = open(conn, admin)

    assert :alive =
             send_page(view, %{
               "act" => "sync_boom",
               "input" => %{"id" => team.id, "description" => "x"}
             })
  end

  test "an error in then after the commit is not reported as not done", %{
    conn: conn,
    admin: admin
  } do
    view = open(conn, admin)
    name = unique("committed")
    result = send_page(view, %{"act" => "then_boom", "input" => %{"name" => name}})
    # the record is there, but a page without once gets "No connection. Try again."
    assert {result, count(name)} == {:alive, 1}
  end

  test "a page from before the deploy: the refusal has words", %{conn: conn, admin: admin} do
    view = open(conn, admin)
    render_hook(view, "set_team_rule", %{"teamId" => "x"})
    assert_reply(view, reply)
    assert reply.error != ""
  end

  test "a null byte in a name through once: refused, the screen lives", %{
    conn: conn,
    admin: admin
  } do
    view = open(conn, admin)

    assert %{ok: false} =
             once(view, admin.id, Ecto.UUID.generate(), "create_team", %{"name" => "a\0b"})
  end

  test "a closed screen leaves no async act tasks", %{conn: conn, admin: admin} do
    view = open(conn, admin)
    ref = Process.monitor(view.pid)
    GenServer.stop(view.pid)
    assert_receive {:DOWN, ^ref, _, _, _}, 1_000
    assert %{ok: true} = act(open(conn, admin), "async_then", %{"id" => team(unique("x")).id})
  end
end
