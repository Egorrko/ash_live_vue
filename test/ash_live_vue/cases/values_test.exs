defmodule AshLiveVue.Cases.ValuesTest do
  @moduledoc "Values nobody has thought of: refused beside their field, and the screen lives."
  use Cases.Case

  import ExUnit.CaptureLog
  require Ash.Query

  @general "Something went wrong. Try again."

  defmodule Screen do
    @moduledoc false
    use Phoenix.LiveView
    use AshLiveVue

    state :search, ""
    state :page, 0
    state :filter, %{}

    data :cards, &__MODULE__.cards/1, on: [Card, :search]

    act :add, Card, :create, add: &%{board_id: &1.board}, hide: [:board_id]
    act :save, Card, :update, instant: true
    act :delete, Card, :destroy, instant: true
    act :edit, Notice, :update, instant: true, refused: "Only an admin may do this"

    def mount(_, session, socket), do: {:ok, session |> mounted(socket) |> AshLiveVue.load()}
    def render(assigns), do: ~H"<p>{inspect(@cards)}</p>"

    def cards(%{current_user: user, search: search} = assigns) do
      Cases.read(:cards, assigns, fn ->
        cards = if search == "", do: Card, else: Ash.Query.filter(Card, title == ^search)
        with {:ok, cards} <- Ash.read(cards, actor: user), do: {:ok, Enum.map(cards, & &1.title)}
      end)
    end
  end

  import AshLiveVue.Test, only: [act: 3, act: 4, set: 2]

  setup %{board: board, conn: conn} do
    Process.flag(:trap_exit, true)
    me = somebody()
    join(me, board)
    card = card(board, "first", %{note: "a note"})
    %{me: me, card: card, view: open(conn, Screen, me, board)}
  end

  # {field, value, reply} of those that are not refused beside their field in words of their own
  defp unsaid(view, tried) do
    {found, _log} =
      with_log(fn ->
        for {field, value} <- tried,
            reply = act(view, :add, Map.merge(%{"title" => "x"}, %{field => value})),
            not match?(%{ok: false, field: ^field}, reply) or reply.error in ["", @general] do
          {field, value, reply}
        end
      end)

    assert alive?(view)
    found
  end

  test "another kind of value, a wrong one, too long a text", %{view: view} do
    tried = [
      {"title", %{"a" => 1}},
      {"title", ["a"]},
      {"title", 5},
      {"title", nil},
      {"title", ""},
      {"title", "   "},
      {"title", String.duplicate("a", 81)},
      {"title", String.duplicate("a", 1_000_000)},
      {"note", %{}},
      {"kind", "epic"},
      {"kind", %{}},
      {"points", "many"},
      {"points", 1.5},
      {"points", []},
      {"price", "cheap"},
      {"price", %{}},
      {"due", "2026-02-30"},
      {"due", "tomorrow"},
      {"due", 5},
      {"tags", "a"},
      {"tags", [%{}]}
    ]

    assert unsaid(view, tried) == []
  end

  # what Ash lets through and PostgreSQL does not
  @kept_nowhere [
    {"title", "a\0b"},
    {"note", "a\0b"},
    {"tags", ["a", "a\0b"]},
    {"points", 2 ** 63},
    {"points", -(2 ** 63) - 1},
    {"points", "99999999999999999999"}
  ]

  test "a null byte, a number too big for its column: refused beside the field", ctx do
    assert unsaid(ctx.view, @kept_nowhere) == []

    for {field, value} <- @kept_nowhere do
      reply = act(ctx.view, :save, %{"id" => ctx.card.id, field => value})
      assert %{ok: false, code: "invalid", field: ^field, error: text} = reply
      assert text in ["has a character that cannot be saved", "is out of range"]
    end

    assert stored(ctx.card).title == "first"
  end

  test "a big number where it has a place", ctx do
    assert %{ok: true} = act(ctx.view, :save, %{id: ctx.card.id, points: 2 ** 63 - 1})
    assert stored(ctx.card).points == 2 ** 63 - 1
    assert %{ok: true} = act(ctx.view, :save, %{id: ctx.card.id, price: "1e30"})
    assert Decimal.equal?(stored(ctx.card).price, Decimal.new("1e30"))
  end

  test "what the field was, with a null byte: refused, the screen lives", ctx do
    input = %{id: ctx.card.id, title: "second"}

    capture_log(fn ->
      reply = act(ctx.view, :save, input, %{"was" => %{title: ["a\0b"]}})
      assert %{ok: false, code: "no_act"} = reply
    end)

    assert alive?(ctx.view)
    assert stored(ctx.card).title == "first"
  end

  @crooked ["abc", 5, -1, "a\0b", nil, [], %{}, %{"title" => "first"}, true]

  test "a crooked id: refused in words without internals, the screen lives", ctx do
    for id <- [String.duplicate("a", 100_000), "" | @crooked] do
      {reply, _log} = with_log(fn -> act(ctx.view, :save, %{id: id, title: "taken"}) end)
      assert %{ok: false} = reply
      assert reply.error != ""
      refute reply.error =~ "Cases"
    end

    assert alive?(ctx.view)
    assert stored(ctx.card).title == "first"
  end

  test "a crooked id is refused as the field `id`, the words do not repeat it", ctx do
    for id <- ["crooked-id", "", 5, "a\0b"], name <- [:save, :delete] do
      input = if name == :save, do: %{id: id, title: "taken"}, else: %{id: id}

      assert %{ok: false, code: "invalid", field: "id", error: "is invalid"} =
               act(ctx.view, name, input)
    end
  end

  test "a null byte, a number too big in a state: refused, the screen lives", %{view: view} do
    log =
      capture_log(fn ->
        for {state, value} <- [
              search: "a\0b",
              page: 2 ** 63,
              filter: %{"words" => ["a\0b"]},
              filter: %{"from" => 2 ** 70}
            ] do
          field = to_string(state)
          assert %{ok: false, code: "invalid", field: ^field} = set(view, %{state => value})
        end
      end)

    assert log =~ "the page sets :search to a text"
    assert log =~ "it has a character that cannot be saved"
    assert alive?(view)
    assert %{ok: true} = set(view, %{search: "first", page: 2, filter: %{}})
    assert shown(view) =~ "first"
  end

  test "an input left out, one too many", ctx do
    assert %{ok: false, field: "title", error: error} = act(ctx.view, :add, %{})
    assert error =~ "required"

    log =
      capture_log(fn ->
        assert %{ok: false, code: "no_act"} = act(ctx.view, :add, %{title: "x", boardId: "b"})
      end)

    assert log =~ "boardId"
    assert alive?(ctx.view)
  end

  test "emptied is nil, left out is as it was", ctx do
    id = ctx.card.id
    assert %{ok: true} = act(ctx.view, :save, %{id: id, title: "other"})
    assert stored(ctx.card).note == "a note"

    for empty <- ["", "  ", nil] do
      change(stored(ctx.card), %{note: "a note"})
      assert %{ok: true} = act(ctx.view, :save, %{id: id, note: empty})
      assert stored(ctx.card).note == nil
    end

    for field <- [:points, :price, :due] do
      assert %{ok: true} = act(ctx.view, :save, Map.put(%{id: id}, field, "")), "#{field}"
      assert Map.get(stored(ctx.card), field) == nil
    end
  end

  # one row that Ash cannot read fails the whole reading, and the library has the error of the loader
  # only: which rows to show without it, it cannot know. usage-rules.md: migrate the rows first
  @tag :weak
  test "a value in the database that the enum no longer has: the other rows are shown", ctx do
    card(ctx.board, "old kind")
    Repo.query!("UPDATE cases_cards SET kind = 'epic' WHERE title = 'old kind'")

    {opened, _log} =
      with_log(fn ->
        try do
          ctx.conn |> live_isolated(Screen, session: session(ctx.me, ctx.board)) |> elem(2)
        rescue
          error -> Exception.message(error)
        end
      end)

    assert opened =~ "first"
  end

  test "an instant act refused by a policy: its words, the data is read again", ctx do
    notice = Ash.create!(Notice, %{text: "kept"}, authorize?: false)
    Repo.query!("DELETE FROM cases_members")
    reads()

    assert %{ok: false, code: "forbidden", error: "Only an admin may do this"} =
             act(ctx.view, :edit, %{id: notice.id, text: "x"})

    assert %{ok: false, error: text} = act(ctx.view, :delete, %{id: ctx.card.id})
    assert text != ""
    assert reads() == [:cards]
    refute shown(ctx.view) =~ "first"
  end
end
