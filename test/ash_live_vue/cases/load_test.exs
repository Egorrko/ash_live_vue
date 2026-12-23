defmodule AshLiveVue.Cases.LoadTest do
  @moduledoc "How often the data is read, and what a closed or a slow screen leaves behind."
  use Cases.Case

  alias Ecto.Adapters.SQL.Sandbox

  defmodule Screen do
    @moduledoc false
    use Phoenix.LiveView
    use AshLiveVue

    data :cards, &__MODULE__.cards/1, on: [{Card, board_id: & &1.board}]
    data :people, &__MODULE__.people/1, on: [{Member, board_id: & &1.board}, Card]

    act :rename, Card, :update, once: true
    act :late, Card, :late, async: true

    def mount(_, session, socket), do: {:ok, session |> mounted(socket) |> AshLiveVue.load()}
    def render(assigns), do: ~H"<p>{Enum.join(@cards)} {@people}</p>"

    def cards(assigns) do
      Cases.read(:cards, assigns, fn ->
        with {:ok, cards} <- Ash.read(Card, actor: assigns.current_user),
             do: {:ok, Enum.map(cards, & &1.title)}
      end)
    end

    def people(assigns),
      do: Cases.read(:people, assigns, fn -> Ash.count(Member, authorize?: false) end)
  end

  defmodule Loading do
    @moduledoc "Its load takes as long as the test wants."
    use Phoenix.LiveView
    use AshLiveVue

    data :cards, &Screen.cards/1, on: [Card]

    def mount(_, session, socket) do
      socket = mounted(session, socket)

      {:ok,
       Demo.Load.connected(socket, [cards: []], fn socket ->
         socket = AshLiveVue.load(socket)
         send(socket.assigns.test, {:loading, self()})
         receive do: (:go -> socket)
       end)}
    end

    def render(assigns), do: ~H"<p>{inspect(@cards)}</p>"
  end

  import AshLiveVue.Test, only: [act: 3, act: 4]

  setup %{board: board} do
    me = somebody()
    join(me, board)
    %{me: me, card: card(board, "first")}
  end

  defp opened(ctx) do
    view = open(ctx.conn, Screen, ctx.me, ctx.board)
    settled(view)
    reads()
    view
  end

  test "a change that has nothing to do with the screen: nothing is read", ctx do
    view = opened(ctx)
    Ash.create!(Notice, %{text: "x"}, authorize?: false)
    join(somebody(), Ecto.UUID.generate())
    settled(view)
    assert reads() == []

    # a card of another board: only the data that hears all cards
    card(Ecto.UUID.generate(), "theirs")
    settled(view)
    assert reads() == [:people]
  end

  test "an own act: each data that it touches is read once, also when it is refused", ctx do
    view = opened(ctx)
    assert %{ok: true} = act(view, :rename, %{id: ctx.card.id, title: "second"})
    assert shown(view) =~ "second"
    settled(view)
    assert Enum.sort(reads()) == [:cards, :people]

    assert %{ok: false} = act(view, :rename, %{id: ctx.card.id, title: ""})
    settled(view)
    assert Enum.sort(reads()) == [:cards, :people]
  end

  test "300 changes at once: a few readings, the last one is on the screen", ctx do
    view = opened(ctx)
    inputs = for n <- 1..300, do: %{board_id: ctx.board, title: "card #{n}."}
    Ash.bulk_create!(inputs, Card, :create, notify?: true, authorize?: false)
    for n <- 1..100, do: change(ctx.card, %{title: "change #{n}."})
    html = settled(view, 400)
    assert html =~ "card 300."
    assert html =~ "change 100."
    read = Enum.frequencies(reads())
    # one for each 50 ms at the most
    assert read.cards in 1..10
    assert read.people == read.cards
  end

  test "one change under 40 open screens: at most `reads` of them read at once", ctx do
    Application.put_env(:ash_live_vue, :reads, 3)
    on_exit(fn -> Application.delete_env(:ash_live_vue, :reads) end)
    views = for _ <- 1..40, do: opened(ctx)
    [now, most] = for _ <- 1..2, do: :counters.new(1, [])

    meanwhile(fn _name, _assigns ->
      :counters.add(now, 1, 1)
      if (n = :counters.get(now, 1)) > :counters.get(most, 1), do: :counters.put(most, 1, n)
      Process.sleep(10)
      :counters.sub(now, 1, 1)
    end)

    change(ctx.card, %{title: "second"})
    for _ <- views, do: assert_receive({:read, :cards, _}, 10_000)
    for view <- views, do: assert(settled(view, 0) =~ "second")
    assert :counters.get(most, 1) in 2..3
  end

  test "a screen that is still loading piles up no messages, and reads once after it", ctx do
    view = open(ctx.conn, Loading, ctx.me, ctx.board)
    assert_receive {:loading, task}, 2_000
    reads()

    for n <- 1..2_000 do
      keys = %{id: Ecto.UUID.generate(), board_id: ctx.board}
      send(view.pid, {:ash_live_vue, :changed, {Card, Map.put(keys, :n, n)}})
    end

    change(ctx.card, %{title: "meanwhile"})
    settled(view)
    assert {:message_queue_len, 0} = Process.info(view.pid, :message_queue_len)
    assert MapSet.size(:sys.get_state(view.pid).socket.private.ash_live_vue.stale) == 1
    assert reads() == []

    send(task, :go)
    assert settled(view) =~ "meanwhile"
    assert reads() == [:cards]
  end

  # a killed task takes its connection with it, so this one has connections of its own
  test "a screen closed in the middle of an async act: no task is left, nothing half done", ctx do
    Process.flag(:trap_exit, true)
    Sandbox.mode(Repo, :auto)
    me = somebody()
    member = join(me, ctx.board)
    card = card(ctx.board, "real")

    on_exit(fn ->
      Sandbox.mode(Repo, :auto)
      Enum.each([card, member, me], &Ash.destroy!(&1, authorize?: false))
      Sandbox.mode(Repo, :manual)
    end)

    view = open(ctx.conn, Screen, me, ctx.board)
    test = self()

    meanwhile(fn
      :act, _changeset ->
        send(test, {:inside, self()})
        Process.sleep(:infinity)

      _name, _assigns ->
        :ok
    end)

    assert %{ok: true, later: "a"} = act(view, :late, %{id: card.id, title: "half"}, %{id: "a"})
    assert_receive {:inside, task}, 2_000
    ref = Process.monitor(task)
    # as LiveView stops when its page is gone
    GenServer.stop(view.pid, {:shutdown, :closed})
    assert_receive {:DOWN, ^ref, _, _, _}, 1_000
    assert stored(card).title == "real"
  end
end
