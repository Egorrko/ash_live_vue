defmodule AshLiveVue.Cases.LongTest do
  @moduledoc "A screen that is open for days: a reading that dies, a database that goes and comes back."
  use Cases.Case

  import ExUnit.CaptureLog

  defmodule Slow do
    @moduledoc false
    use Phoenix.LiveView
    use AshLiveVue

    data :cards, &__MODULE__.cards/1, on: [Card], async: true

    def mount(_, session, socket) do
      {:ok, session |> mounted(socket) |> assign(cards: nil) |> AshLiveVue.load()}
    end

    def render(assigns), do: ~H"<p>{inspect(@cards)} {inspect(@flash)}</p>"

    def cards(assigns) do
      dies = fn -> raise "connection closed" end

      case :persistent_term.get({__MODULE__, :dies}, false) do
        true -> dies.()
        :in_task -> Tasks |> Task.Supervisor.async_nolink(dies) |> Task.await()
        false -> :ok
      end

      Cases.read(:cards, assigns, fn ->
        with {:ok, cards} <- Ash.read(Card, actor: assigns.current_user),
             do: {:ok, Enum.map(cards, & &1.title)}
      end)
    end
  end

  defmodule Screen do
    @moduledoc false
    use Phoenix.LiveView
    use AshLiveVue

    data :cards, &Slow.cards/1, on: [Card]
    act :rename, Card, :update, once: true, actor: &__MODULE__.fresh/1

    def mount(_, session, socket), do: {:ok, session |> mounted(socket) |> AshLiveVue.load()}
    def render(assigns), do: ~H"<p>{inspect(@cards)}</p>"

    def fresh(%{current_user: %{id: id}}), do: Ash.get!(Cases.Person, id, authorize?: false)
  end

  import AshLiveVue.Test, only: [once: 5]

  setup %{board: board} do
    Process.flag(:trap_exit, true)
    on_exit(fn -> :persistent_term.erase({Slow, :dies}) end)
    me = somebody()
    join(me, board)
    %{me: me, card: card(board, "first")}
  end

  # to the application a database that is not there is an error of each query
  defp without(table, fun) do
    Repo.query!("ALTER TABLE #{table} RENAME TO away")
    {result, _log} = with_log(fun)
    Repo.query!("ALTER TABLE away RENAME TO #{table}")
    result
  end

  test "async data that dies: the old rows stay, the person is told, the next change is read",
       ctx do
    view = open(ctx.conn, Slow, ctx.me, ctx.board)
    assert done(view) =~ "first"

    # more than once: no reading leaves the screen deaf
    for n <- 1..3 do
      :persistent_term.put({Slow, :dies}, true)

      capture_log(fn ->
        change(ctx.card, %{title: "unread #{n}"})
        html = settled(view)
        refute html =~ "unread #{n}"
        assert html =~ if(n == 1, do: "first", else: "read #{n - 1}")
        assert html =~ "Something went wrong"
        refute html =~ "connection closed"
      end)

      :persistent_term.put({Slow, :dies}, false)
      change(ctx.card, %{title: "read #{n}"})
      assert settled(view) =~ ~s([&quot;read #{n}&quot;])
    end
  end

  test "a loader whose own task, not linked, dies: as one that dies itself", ctx do
    start_supervised!({Task.Supervisor, name: Tasks})
    view = open(ctx.conn, Slow, ctx.me, ctx.board)
    done(view)
    :persistent_term.put({Slow, :dies}, :in_task)

    capture_log(fn ->
      change(ctx.card, %{title: "second"})
      assert settled(view) =~ "first"
    end)

    :persistent_term.put({Slow, :dies}, false)
    change(ctx.card, %{title: "third"})
    assert settled(view) =~ "third"
  end

  # a task of the loader is linked to the reading, and that to the LiveView: when it dies, the screen
  # dies and is opened again. To hold it the reading would have to trap exits, and then it would
  # outlive a closed screen. usage-rules.md: `async_nolink`, or no task of one's own
  @tag :weak
  test "a loader whose own task dies: the screen lives, the next change is read", ctx do
    view = open(ctx.conn, Slow, ctx.me, ctx.board)
    done(view)
    # `Cases.read/3` awaits it in a task, as a loader does with two queries at once
    meanwhile(fn _name, _assigns -> raise "connection closed" end)

    capture_log(fn ->
      change(ctx.card, %{title: "second"})
      Process.sleep(200)
    end)

    assert alive?(view)
    nothing_meanwhile()
    change(ctx.card, %{title: "third"})
    assert settled(view) =~ "third"
  end

  for table <- ["cases_people", "cases_cards"] do
    test "a reconnect without #{table}: it fails, then the same session opens", ctx do
      session = session(ctx.me, ctx.board)
      open = fn -> live_isolated(ctx.conn, Screen, session: session) end

      failed =
        without(unquote(table), fn ->
          try do
            open.()
          rescue
            error -> {:raised, error}
          catch
            :exit, reason -> {:raised, reason}
          end
        end)

      # not an empty screen, and not one of nobody: the page tries again
      assert {:raised, _} = failed
      assert {:ok, view, _} = open.()
      assert shown(view) =~ "first"
    end
  end

  test "an act without a database: refused, the screen lives, its number is not spent", ctx do
    view = open(ctx.conn, Screen, ctx.me, ctx.board)
    input = %{id: ctx.card.id, title: "second"}

    id = Ecto.UUID.generate()

    assert %{ok: false, error: "Something went wrong. Try again."} =
             without("ash_once_marks", fn -> once(view, ctx.me.id, id, :rename, input) end)

    assert stored(ctx.card).title == "first"
    assert %{ok: true} = once(view, ctx.me.id, id, :rename, input)
    assert stored(ctx.card).title == "second"
  end
end
