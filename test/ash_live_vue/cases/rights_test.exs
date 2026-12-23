defmodule AshLiveVue.Cases.RightsTest do
  @moduledoc "A right that changes while the screen is open, and what a refusal gives away."
  use Cases.Case

  import ExUnit.CaptureLog

  alias Ecto.Adapters.SQL.Sandbox

  defmodule Board do
    @moduledoc "The policy of a card looks into the memberships; the screen names them in `on:`."
    use Phoenix.LiveView
    use AshLiveVue

    data :cards, &__MODULE__.cards/1,
      on: [{Card, board_id: & &1.board}, {Member, person_id: & &1.current_user.id}]

    act :add_card, Card, :create, add: &%{board_id: &1.board}, hide: [:board_id]
    act :rename, Card, :update, instant: true, once: true
    act :delete, Card, :destroy, instant: true
    act :late, Card, :late
    act :late_destroy, Card, :late_destroy
    act :late_once, Card, :late, once: true
    act :locked, Card, :locked
    act :slow, Card, :late, async: true

    def mount(_, session, socket), do: {:ok, session |> mounted(socket) |> AshLiveVue.load()}
    def render(assigns), do: ~H"<p>{inspect(@cards)}</p>"

    def cards(%{current_user: user, board: board} = assigns) do
      Cases.read(:cards, assigns, fn ->
        with {:ok, cards} <- Ash.read(Card, actor: user),
             do: {:ok, for(c <- cards, c.board_id == board, do: c.title)}
      end)
    end
  end

  defmodule Unnamed do
    @moduledoc "`on:` names every resource the loader reads, and not the one its policy reads."
    use Phoenix.LiveView
    use AshLiveVue

    data :cards, &Board.cards/1, on: [Card]

    def mount(_, session, socket), do: {:ok, session |> mounted(socket) |> AshLiveVue.load()}
    def render(assigns), do: ~H"<p>{inspect(@cards)}</p>"
  end

  defmodule Notices do
    @moduledoc "The policy reads the role: the person is read again, for the acts and the data."
    use Phoenix.LiveView
    use AshLiveVue

    data :notices, &__MODULE__.notices/1, on: [Notice, Cases.Person]
    act :edit, Notice, :update, actor: &__MODULE__.fresh/1

    def mount(_, session, socket), do: {:ok, session |> mounted(socket) |> AshLiveVue.load()}
    def render(assigns), do: ~H"<p>{inspect(@notices)}</p>"

    def fresh(%{current_user: %{id: id}}) do
      case Ash.get(Cases.Person, id, authorize?: false, not_found_error?: false) do
        {:ok, person} -> person
        {:error, error} -> raise error
      end
    end

    def notices(assigns) do
      with {:ok, notices} <- Ash.read(Notice, actor: fresh(assigns)),
           do: {:ok, Enum.map(notices, & &1.text)}
    end
  end

  defmodule Acts do
    @moduledoc "The acts alone: no data of the screen is refused with them."
    use Phoenix.LiveView
    use AshLiveVue

    act :edit, Notice, :update, actor: &Notices.fresh/1, once: true
    act :edit_as_mounted, Notice, :update

    def mount(_, session, socket), do: {:ok, session |> mounted(socket) |> AshLiveVue.load()}
    def render(assigns), do: ~H"<p>open</p>"
  end

  import AshLiveVue.Test, only: [act: 3, act: 4, once: 5]

  setup %{board: board} do
    Process.flag(:trap_exit, true)
    me = somebody()
    %{me: me, member: join(me, board), card: card(board, "first")}
  end

  defp notice, do: Ash.create!(Notice, %{text: "secret plan"}, authorize?: false)

  describe "a membership that ends while the screen is open" do
    test "the data goes, nothing new comes, the acts are refused; it comes back with it", ctx do
      view = open(ctx.conn, Board, ctx.me, ctx.board)
      assert shown(view) =~ "first"

      leave(ctx.member)
      refute settled(view) =~ "first"
      card(ctx.board, "second")
      refute settled(view) =~ "second"

      assert %{ok: false, code: "gone"} = act(view, :rename, %{id: ctx.card.id, title: "x"})
      assert %{ok: false, code: "gone"} = act(view, :delete, %{id: ctx.card.id})
      assert %{ok: false, code: "forbidden"} = act(view, :add_card, %{title: "x"})

      join(ctx.me, ctx.board)
      html = settled(view)
      assert html =~ "first"
      assert html =~ "second"
      assert %{ok: true} = act(view, :rename, %{id: ctx.card.id, title: "again"})
    end

    # usage-rules.md: `on:` names what the policy reads, too. AshLiveVue.Check does not say it
    @tag :weak
    test "a screen that names in `on:` only what its loader reads", ctx do
      view = open(ctx.conn, Unnamed, ctx.me, ctx.board)
      assert shown(view) =~ "first"
      leave(ctx.member)
      refute settled(view) =~ "first"
    end
  end

  test "a record moved away leaves the screen that hears one owner's records", ctx do
    view = open(ctx.conn, Board, ctx.me, ctx.board)
    assert shown(view) =~ "first"
    Ash.update!(ctx.card, %{board_id: Ecto.UUID.generate()}, action: :move, authorize?: false)
    refute settled(view) =~ "first"
  end

  describe "a role" do
    setup ctx do
      %{me: role(ctx.me, :admin), notice: notice()}
    end

    test "taken away: the acts are refused in both tabs, given back: they work", ctx do
      tabs = [one, two] = for _ <- 1..2, do: open(ctx.conn, Acts, ctx.me, ctx.board)
      input = %{id: ctx.notice.id, text: "plan B"}
      assert %{ok: true} = act(one, :edit, input)

      role(ctx.me, :blocked)
      for view <- tabs, do: assert(%{ok: false, code: "forbidden"} = act(view, :edit, input))

      assert %{ok: false, code: "forbidden"} =
               once(two, ctx.me.id, Ecto.UUID.generate(), :edit, input)

      role(ctx.me, :admin)
      for view <- tabs, do: assert(%{ok: true} = act(view, :edit, input))
    end

    test "without `actor:` the person stays who they were at the mount", ctx do
      view = open(ctx.conn, Acts, ctx.me, ctx.board)
      role(ctx.me, :blocked)
      assert %{ok: true} = act(view, :edit_as_mounted, %{id: ctx.notice.id, text: "as before"})
    end

    test "signed out elsewhere, the person is no longer known: refused, the screen lives", ctx do
      view = open(ctx.conn, Acts, ctx.me, ctx.board)
      Ash.destroy!(again(ctx.me), authorize?: false)
      assert %{ok: false, code: "forbidden"} = act(view, :edit, %{id: ctx.notice.id, text: "x"})
      assert alive?(view)
    end

    # a policy that asks the actor alone answers a reading with Forbidden, not with no rows
    test "taken away: the screen goes with its data and does not open; given back, it opens",
         ctx do
      view = open(ctx.conn, Notices, ctx.me, ctx.board)
      assert shown(view) =~ "secret plan"
      ref = Process.monitor(view.pid)

      capture_log(fn ->
        role(ctx.me, :blocked)
        assert_receive {:DOWN, ^ref, _, _, {%Ash.Error.Forbidden{}, _}}, 1_000

        assert_raise Ash.Error.Forbidden, fn ->
          live_isolated(ctx.conn, Notices, session: session(ctx.me, ctx.board))
        end
      end)

      role(ctx.me, :admin)
      assert ctx.conn |> open(Notices, ctx.me, ctx.board) |> shown() =~ "secret plan"
    end

    # the refused act itself reads its data again: the answer goes first
    test "taken away: an act on the screen is refused in words", ctx do
      view = open(ctx.conn, Notices, ctx.me, ctx.board)
      Repo.query!("UPDATE cases_people SET role = 'blocked'")

      {reply, _log} =
        with_log(fn ->
          try do
            act(view, :edit, %{id: ctx.notice.id, text: "x"})
          catch
            :exit, _ -> :dead
          end
        end)

      assert %{ok: false, code: "forbidden"} = reply
    end
  end

  describe "a click on what has just gone" do
    # Another person's delete is on a connection of its own, or the refused act would take it back.
    # Without `$callers`, by which a task finds the connection of the screen
    defp race(ctx) do
      Sandbox.mode(Repo, :auto)
      me = somebody()
      real = [card, _member, _me] = [card(ctx.board, "real"), join(me, ctx.board), me]

      on_exit(fn ->
        Sandbox.mode(Repo, :auto)
        Repo.query!("DELETE FROM cases_cards WHERE title = 'real'")
        Repo.query!("DELETE FROM ash_once_marks WHERE owner = $1", [me.id])

        for %kind{} = record when kind != Card <- real,
            do: Ash.destroy!(record, authorize?: false)

        Sandbox.mode(Repo, :manual)
      end)

      meanwhile(fn
        :act, _changeset ->
          {_pid, ref} =
            spawn_monitor(fn -> Repo.query!("DELETE FROM cases_cards WHERE title = 'real'") end)

          assert_receive {:DOWN, ^ref, _, _, :normal}, 2_000

        _name, _assigns ->
          :ok
      end)

      {open(ctx.conn, Board, me, ctx.board), me, card}
    end

    test "before the click: gone, the screen lives and shows it no more", ctx do
      view = open(ctx.conn, Board, ctx.me, ctx.board)
      Repo.query!("DELETE FROM cases_cards")

      for name <- [:rename, :delete] do
        input = if name == :rename, do: %{title: "x"}, else: %{}
        assert %{ok: false, code: "gone"} = act(view, name, Map.put(input, :id, ctx.card.id))
      end

      refute shown(view) =~ "first"
    end

    for name <- [:late, :late_destroy] do
      test "between its reading and its change, #{name}: gone, no internals", ctx do
        {view, _me, card} = race(ctx)
        input = if unquote(name) == :late, do: %{title: "x"}, else: %{}
        reply = act(view, unquote(name), Map.put(input, :id, card.id))
        assert %{ok: false} = reply
        refute reply.error =~ "Cases"
        assert reply.code == "gone"
        assert reply.error == "It is no longer there."
        refute shown(view) =~ "real"
      end
    end

    test "the same of an act that is `once`", ctx do
      {view, me, card} = race(ctx)
      input = %{id: card.id, title: "x"}

      assert %{ok: false, code: "gone", error: "It is no longer there."} =
               once(view, me.id, Ecto.UUID.generate(), :late_once, input)
    end

    # `optimistic_lock` of the application: the update found no row, and the record is there
    test "a record that is there and has changed: conflict, no internals", ctx do
      view = open(ctx.conn, Board, ctx.me, ctx.board)

      assert %{ok: false, code: "conflict", error: "Someone else has changed it meanwhile."} =
               reply = act(view, :locked, %{id: ctx.card.id, title: "x"})

      refute Map.has_key?(reply, :field)
      assert stored(ctx.card).title == "first"
    end
  end

  test "another's record is refused as one that is not there, by every way", ctx do
    theirs = card(Ecto.UUID.generate(), "theirs")
    view = open(ctx.conn, Board, ctx.me, ctx.board)

    for {name, input} <- [rename: %{title: "x"}, delete: %{}, late: %{title: "x"}],
        # a wrong input must not be told of only when the record is there
        input <- [input, if(name == :delete, do: %{}, else: %{title: ""})] do
      [other, none] =
        for id <- [theirs.id, Ecto.UUID.generate()], do: act(view, name, Map.put(input, :id, id))

      assert other == none
      assert %{ok: false, code: "gone", error: "It is no longer there."} = other
    end

    [other, none] =
      for id <- [theirs.id, Ecto.UUID.generate()] do
        once(view, ctx.me.id, Ecto.UUID.generate(), :rename, %{id: id, title: "x"})
      end

    assert other == none
    assert stored(theirs).title == "theirs"
  end

  # the policies are asked when the action begins; a long action asks again itself
  test "a right taken away in the middle of an action does not stop it", ctx do
    view = open(ctx.conn, Board, ctx.me, ctx.board)
    meanwhile(fn _, _ -> Repo.query!("DELETE FROM cases_members") end)

    assert %{ok: true, later: "a"} =
             act(view, :slow, %{id: ctx.card.id, title: "done"}, %{id: "a"})

    done(view)
    assert_push_event(view, "ash:done", %{id: "a", reply: %{ok: true}})
    refute settled(view) =~ "done"
    assert stored(ctx.card).title == "done"
  end
end
