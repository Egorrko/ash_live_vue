defmodule AshLiveVue.Cases.OrderTest do
  @moduledoc "What comes first: a change against a reading, an answer against a newer question."
  use Cases.Case

  alias AshLiveVue.Slots

  defmodule Screen do
    @moduledoc false
    use Phoenix.LiveView
    use AshLiveVue

    state :kind, "task"
    state :open, false

    data :cards, &__MODULE__.cards/1, on: [Card, :kind]
    act :rename, Card, :update, instant: true
    act :fails_after, Card, :fails_after

    def mount(_, session, socket), do: {:ok, session |> mounted(socket) |> AshLiveVue.load()}
    def render(assigns), do: ~H"<p>{@kind} {@open} {inspect(@cards)}</p>"

    def cards(assigns) do
      Cases.read(:cards, assigns, fn ->
        with {:ok, cards} <- Ash.read(Card, actor: assigns.current_user),
             do: {:ok, for(c <- cards, to_string(c.kind) == assigns.kind, do: c.title)}
      end)
    end
  end

  defmodule Slow do
    @moduledoc "The same with a slow reading, as usage-rules.md has it."
    use Phoenix.LiveView
    use AshLiveVue

    state :kind, "task"

    data :cards, &Screen.cards/1, on: [Card, :kind], async: true, loading: fn _ -> nil end
    act :rename, Card, :update

    def mount(_, session, socket), do: {:ok, session |> mounted(socket) |> AshLiveVue.load()}
    def render(assigns), do: ~H"<p>{@kind} {inspect(@cards)}</p>"
  end

  defmodule InTask do
    @moduledoc "The filter comes from the address, a task loads what belongs to it."
    use Phoenix.LiveView
    use AshLiveVue

    data :cards, &Screen.cards/1, on: [Card, :kind], async: true, loading: fn _ -> nil end

    def mount(_, session, socket),
      do: {:ok, session |> mounted(socket) |> assign(kind: "task") |> AshLiveVue.load()}

    def render(assigns), do: ~H"<p>{@kind} {inspect(@cards)}</p>"

    def handle_info({:open, kind}, socket) do
      load = fn -> socket |> assign(kind: kind) |> AshLiveVue.refresh(:kind) end
      {:noreply, start_async(socket, :open, load)}
    end

    def handle_async(:open, {:ok, loaded}, socket),
      do: {:noreply, assign(socket, Map.take(loaded.assigns, [:kind, :cards]))}
  end

  import AshLiveVue.Test, only: [act: 3, set: 2]

  defmodule Narrowed do
    @moduledoc "The records of one kind: `kind` is an attribute, not a key of another resource."
    use Phoenix.LiveView
    use AshLiveVue

    data :cards, &Screen.cards/1, on: [{Card, kind: fn _ -> :task end}]

    def mount(_, session, socket),
      do: {:ok, session |> mounted(socket) |> assign(kind: "task") |> AshLiveVue.load()}

    def render(assigns), do: ~H"<p>{inspect(@cards)}</p>"
  end

  setup %{board: board} do
    me = somebody()
    %{me: me, member: join(me, board), card: card(board, "first")}
  end

  # the reading waits until the test says `:go` to the process that it is told of
  defp hold do
    test = self()

    meanwhile(fn _name, %{kind: kind} ->
      send(test, {:held, kind, self()})
      receive do: (:go -> :ok)
    end)
  end

  defp held(kind) do
    assert_receive {:held, ^kind, pid}, 2_000
    pid
  end

  defp go(pid), do: send(pid, :go)

  test "a change after the reading, before the screen is open", ctx do
    # once for the page, once for the live screen
    meanwhile(fn _name, _assigns ->
      nothing_meanwhile()
      change(ctx.card, %{title: "while the page was read"})

      meanwhile(fn _name, _assigns ->
        nothing_meanwhile()
        card(ctx.board, "while the screen was read")
      end)
    end)

    view = open(ctx.conn, Screen, ctx.me, ctx.board)
    refute shown(view) =~ "while the screen"
    html = settled(view)
    assert html =~ "while the page was read"
    assert html =~ "while the screen was read"
  end

  # the library sees a repo as in production, where a reading may be killed; no reading of these
  # tests has the connection at that moment
  defp no_sandbox,
    do: config(Repo, Keyword.delete(Application.get_env(:ash_live_vue, Repo), :pool))

  defp config(key, value) do
    before = Application.get_env(:ash_live_vue, key)
    Application.put_env(:ash_live_vue, key, value)
    on_exit(fn -> Application.put_env(:ash_live_vue, key, before) end)
  end

  test "a change while async data is read: what was read is shown, then read once more", ctx do
    view = open(ctx.conn, Slow, ctx.me, ctx.board)
    done(view)
    hold()
    change(ctx.card, %{title: "second"})
    second = held("task")
    change(ctx.card, %{title: "third"})
    refute_receive {:held, _, _}, 200
    go(second)
    third = held("task")
    assert shown(view) =~ "second"
    go(third)
    assert settled(view) =~ "third"
    refute_receive {:held, _, _}, 200
  end

  test "an own act while async data is read: its change is read without a pause", ctx do
    view = open(ctx.conn, Slow, ctx.me, ctx.board)
    done(view)
    hold()
    change(ctx.card, %{title: "second"})
    second = held("task")
    # a long reading, after which others' changes would wait three times as long
    Process.sleep(500)
    assert %{ok: true} = act(view, :rename, %{id: ctx.card.id, title: "mine"})
    assert shown(view) =~ "first"
    go(second)
    assert_receive {:held, "task", mine}, 500
    go(mine)
    assert settled(view) =~ "mine"
  end

  test "a filter changed while the change of another is read: its answer is not shown", ctx do
    card(ctx.board, "a bug", %{kind: :bug})
    view = open(ctx.conn, Slow, ctx.me, ctx.board)
    done(view)
    hold()
    change(ctx.card, %{title: "second"})
    task = held("task")
    set(view, %{kind: "bug"})
    bug = held("bug")
    go(task)
    assert settled(view) =~ "bug nil"
    go(bug)
    assert settled(view) =~ ~s(bug [&quot;a bug&quot;])
  end

  test "a filter changed by a task that loads: the answer for the one before is not shown", ctx do
    card(ctx.board, "a bug", %{kind: :bug})
    view = open(ctx.conn, InTask, ctx.me, ctx.board)
    done(view)
    hold()
    change(ctx.card, %{title: "second"})
    task = held("task")
    send(view.pid, {:open, "bug"})
    bug = held("bug")
    go(task)
    assert settled(view) =~ "bug nil"
    go(bug)
    assert settled(view) =~ ~s(bug [&quot;a bug&quot;])
  end

  test "a filter changed twice, the first answer comes last", ctx do
    card(ctx.board, "a bug", %{kind: :bug})
    view = open(ctx.conn, Slow, ctx.me, ctx.board)
    done(view)
    hold()
    set(view, %{kind: "bug"})
    bug = held("bug")
    set(view, %{kind: "task"})
    task = held("task")
    go(task)
    assert settled(view) =~ ~s(task [&quot;first&quot;])
    go(bug)
    assert settled(view) =~ ~s(task [&quot;first&quot;])
  end

  test "rows of the filter before are not shown as rows of the new one", ctx do
    view = open(ctx.conn, Slow, ctx.me, ctx.board)
    assert done(view) =~ "first"
    hold()
    set(view, %{kind: "bug"})
    html = shown(view)
    assert html =~ "bug nil"
    go(held("bug"))
  end

  test "a change of another person does not take the rows off a slow screen", ctx do
    view = open(ctx.conn, Slow, ctx.me, ctx.board)
    assert done(view) =~ "first"
    hold()
    card(ctx.board, "second")
    reading = held("task")
    html = shown(view)
    go(reading)
    assert html =~ "first"
  end

  test "changes that come faster than the reading do not keep the screen from its data", ctx do
    view = open(ctx.conn, Slow, ctx.me, ctx.board)
    done(view)
    meanwhile(fn _name, _assigns -> Process.sleep(200) end)

    seen =
      for n <- 1..20 do
        change(ctx.card, %{title: "change #{n}"})
        settled(view, 80)
      end

    assert Enum.any?(seen, &(&1 =~ "change"))
  end

  test "a reading nobody waits for is stopped", ctx do
    no_sandbox()
    view = open(ctx.conn, Slow, ctx.me, ctx.board)
    done(view)
    reads()
    hold()

    going =
      for n <- 1..10 do
        kind = if rem(n, 2) == 0, do: "task", else: "bug"
        set(view, %{kind: kind})
        assert_receive {:read, :cards, reader}, 2_000
        {reader, held(kind)}
      end

    alive = Enum.count(going, fn {reader, _} -> Process.alive?(reader) end)
    for {_, waiting} <- going, do: go(waiting)
    assert alive == 1
  end

  test "a stopped reading gives its turn back", ctx do
    no_sandbox()
    config(:reads, 1)
    view = open(ctx.conn, Slow, ctx.me, ctx.board)
    done(view)
    hold()
    change(ctx.card, %{title: "second"})
    held("task")
    assert Slots.take(Slots.reads(), 1) == nil
    set(view, %{kind: "bug"})
    go(held("bug"))
    assert slot = Slots.take(Slots.reads(), 1_000)
    Slots.give(slot)
  end

  # a killed task takes the connection of the sandbox with it, the only one of the test
  test "in a test of an application the reading ends by itself, the connection stays", ctx do
    meanwhile(fn _name, _assigns -> Repo.query!("SELECT pg_sleep(0.1)") end)
    view = open(ctx.conn, Slow, ctx.me, ctx.board)
    for kind <- ["bug", "task", "bug", "task"], do: set(view, %{kind: kind}) && Process.sleep(30)
    assert done(view) =~ ~s(task [&quot;first&quot;])
    assert stored(ctx.card).title == "first"
  end

  test "an `on:` narrowed by what no message tells is a mistake at the build" do
    assert [mistake] = AshLiveVue.Check.mistakes(Narrowed)
    text = AshLiveVue.Mistake.show(mistake)
    assert text =~ "data :cards waits for changes of Cases.Card by :kind, which no change tells"
    assert text =~ "order_test.exs:"
    assert text =~ "it tells :id, :board_id"
    assert text =~ "on: [Card]"
    assert AshLiveVue.Check.mistakes(Screen) == []
  end

  describe "who is told of a record that moves:" do
    setup ctx do
      Phoenix.PubSub.subscribe(Demo.PubSub, "ash_live_vue:#{inspect(Card)}")
      Map.put(ctx, :other, Ecto.UUID.generate())
    end

    # in another process: who makes a change is not told of it
    defp elsewhere(fun), do: fun |> Task.async() |> Task.await()

    defp told(all \\ []) do
      receive do
        {:ash_live_vue, :changed, {Card, %{board_id: board}}} -> told([board | all])
        {:ash_live_vue, :changed, Card} -> told([:all | all])
      after
        100 -> Enum.sort(all)
      end
    end

    test "both boards", %{board: board, other: other} = ctx do
      elsewhere(fn ->
        Ash.update!(ctx.card, %{board_id: other}, action: :move, authorize?: false)
      end)

      assert told() == Enum.sort([board, other])
    end

    test "one that stays where it is, once", %{board: board} = ctx do
      elsewhere(fn -> change(ctx.card, %{title: "newer"}) end)
      assert told() == [board]
      elsewhere(fn -> Ash.destroy!(ctx.card, authorize?: false) end)
      assert told() == [board]
    end

    test "in one UPDATE of many, where nobody knows whose they were: all", ctx do
      move = fn action, input ->
        elsewhere(fn ->
          Ash.bulk_update!(Card, action, input,
            notify?: true,
            strategy: :atomic,
            authorize?: false
          )
        end)
      end

      move.(:move, %{board_id: ctx.other})
      assert told() == Enum.sort([:all, ctx.other])
      move.(:update, %{title: "newer"})
      assert told() == [ctx.other]
    end
  end

  test "a state that no data names: nothing is read, nothing goes back", ctx do
    view = open(ctx.conn, Screen, ctx.me, ctx.board)
    change(ctx.card, %{title: "newer"})
    assert settled(view) =~ "newer"
    reads()
    set(view, %{open: true})
    html = settled(view)
    assert html =~ "task true"
    assert html =~ "newer"
    assert reads() == []
  end

  test "an act that is rolled back: refused, no other screen reads", ctx do
    mine = open(ctx.conn, Screen, ctx.me, ctx.board)
    other = somebody()
    join(other, ctx.board)
    settled(mine)
    theirs = open(ctx.conn, Screen, other, ctx.board)
    reads()

    assert %{ok: false, field: "title"} =
             act(mine, :fails_after, %{id: ctx.card.id, title: "never"})

    settled(theirs)
    # its own data after a refusal, once
    assert reads() == [:cards]
    assert stored(ctx.card).title == "first"

    assert %{ok: true} = act(mine, :rename, %{id: ctx.card.id, title: "renamed"})
    assert shown(mine) =~ "renamed"
    assert settled(theirs) =~ "renamed"
    assert reads() == [:cards, :cards]
  end

  test "who is told of a change finds it in the database, on another connection" do
    test = self()

    spawn_link(fn ->
      Phoenix.PubSub.subscribe(Demo.PubSub, "ash_live_vue:#{inspect(Team)}")
      send(test, :listening)
      receive do: ({:ash_live_vue, :changed, {Team, %{id: id}}} -> send(test, {:found, real(id)}))
    end)

    assert_receive :listening
    name = unique("committed")

    team =
      Ecto.Adapters.SQL.Sandbox.unboxed_run(Repo, fn ->
        {:ok, team} =
          Ash.transact([Team], fn ->
            team = team(name)
            # a slow end of the transaction: whoever was told too early would find nothing
            Process.sleep(200)
            team
          end)

        team
      end)

    assert_receive {:found, found}, 2_000

    Ecto.Adapters.SQL.Sandbox.unboxed_run(Repo, fn -> Ash.destroy!(team, authorize?: false) end)
    assert found == name
  end

  defp real(id) do
    Ecto.Adapters.SQL.Sandbox.unboxed_run(Repo, fn ->
      with {:ok, team} <- Ash.get(Team, id, authorize?: false), do: team.name
    end)
  end

  test "the second tab of the same person hears the first", ctx do
    [first, second] = for _ <- 1..2, do: open(ctx.conn, Screen, ctx.me, ctx.board)
    assert %{ok: true} = act(first, :rename, %{id: ctx.card.id, title: "from the first tab"})
    assert settled(second) =~ "from the first tab"
  end
end
