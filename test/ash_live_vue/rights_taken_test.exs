defmodule AshLiveVue.RightsTakenTest do
  @moduledoc "A right taken away while the page is open: each planted mistake is named, the mended page passes."
  # the planted mistake is one for the system
  use Demo.Case, async: false

  import Phoenix.ConnTest, only: [get: 2]

  alias AshLiveVue.Rights
  alias Lists.{Item, ListLive, LogLive, Member}

  defmodule Items do
    @moduledoc "All that the person may read."
    use Phoenix.LiveView
    use AshLiveVue
    import LiveVue

    on_mount Lists.Login
    data :items, &__MODULE__.items/1, on: Lists.on(Item)
    act :delete_item, Item, :destroy

    def mount(_params, _session, socket), do: {:ok, AshLiveVue.load(socket)}

    def render(assigns) do
      ~H"""
      <.vue v-component="Items" v-socket={@socket} v-ssr={false} items={@items} />
      """
    end

    def items(%{current_user: user}) do
      with {:ok, items} <- Ash.read(Item, actor: user),
           do: {:ok, Enum.map(items, &%{id: &1.id, title: &1.title})}
    end
  end

  setup %{conn: conn} do
    on_exit(&Lists.heal/0)
    [owner, member] = for name <- ~w(owner member), do: Lists.user(name)
    home = Lists.new_list("Home", owner)
    membership = Lists.join(home, member)
    milk = Lists.item(home, "Milk")
    paths = %{ListLive => "/lists/#{home.id}", LogLive => "/log"}

    opts = [
      open: fn
        Items ->
          live_isolated(conn, Items, session: %{"user" => member.id})

        screen ->
          conn |> Plug.Test.init_test_session(%{"user" => member.id}) |> live(paths[screen])
      end,
      take: fn -> Ash.destroy!(membership, authorize?: false) end,
      records: [home: home, milk: milk],
      acts: %{
        ListLive => [
          # only the owner may: it says nothing here
          rename_list: %{id: home.id, title: "x"},
          add_item: %{listId: home.id, title: "x"},
          delete_item: %{id: milk.id}
        ],
        Items => [delete_item: %{id: milk.id}],
        LogLive => [delete_item: %{id: milk.id}]
      }
    ]

    %{opts: opts, membership: membership}
  end

  defp failed(opts),
    do: assert_raise(ExUnit.AssertionError, fn -> Rights.taken_away!(opts) end).message

  defp only(opts, screen), do: Keyword.update!(opts, :acts, &Map.take(&1, [screen]))

  defp without(opts, screen), do: Keyword.update!(opts, :acts, &Map.delete(&1, screen))

  test "a page that ends with the right, and nothing of it stays", ctx do
    assert ctx.opts |> without(LogLive) |> Rights.taken_away!() == :ok
    # the right was taken for the time of the test alone
    assert Ash.get!(Member, ctx.membership.id, authorize?: false)
    refute Process.info(self(), :trap_exit) == {:trap_exit, true}
  end

  test "a policy and a read by the person as they were at the mount", %{opts: opts} do
    Lists.plant(:old_actor)
    message = opts |> only(Items) |> failed()
    assert message =~ "act :delete_item is carried out after the right has been taken away"
    assert message =~ "A page opened anew is refused"
    assert message =~ "give the act `actor: &fresh_user/1`"

    assert message =~ "milk (items  {id, title}) is on the open page of"
    assert message =~ "the loader has the person as they were at the mount"
  end

  test "what is no data and was put there once", %{opts: opts} do
    message = opts |> only(LogLive) |> failed()
    assert message =~ "milk (log  {id, title}) is on the open page of Lists.LogLive also when"
    refute message =~ "milk (page"
  end

  test "data that does not hear of the resource that gives the right", %{opts: opts} do
    Lists.plant(:deaf)
    message = opts |> only(Items) |> failed()
    assert message =~ "milk (items  {id, title}) stays on the open page of"
    assert message =~ "name in on: of the data the resource that gives the right"
    refute message =~ "act :delete_item"
  end

  test "a right that is not taken, and an act that may go on", %{opts: opts} do
    opts = only(opts, Items)
    opts = Keyword.put(opts, :take, fn -> :ok end)
    assert failed(opts) =~ "A page opened anew may too"

    still = %{Items => [delete_item: "anybody may"]}
    assert Rights.taken_away!(Keyword.put(opts, :still, still)) == :ok
  end

  test "what would prove nothing is red", %{opts: opts} do
    stranger = Lists.user("stranger")
    conn = Phoenix.ConnTest.build_conn() |> Plug.Test.init_test_session(%{"user" => stranger.id})
    as_stranger = Keyword.put(opts, :open, fn _ -> live(conn, "/log") end)
    assert as_stranger |> only(LogLive) |> failed() =~ "nothing to lose on Lists.LogLive"

    assert opts |> Keyword.put(:acts, %{LogLive => []}) |> failed() =~ "has no example"
    still = %{LogLive => [delete_item: ""]}
    assert opts |> Keyword.put(:still, still) |> failed() =~ "each with the reason"
  end
end
