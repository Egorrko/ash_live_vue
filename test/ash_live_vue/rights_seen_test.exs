defmodule AshLiveVue.RightsSeenTest do
  @moduledoc """
  What each person sees, and what the ids of others do, against `lists_rights.txt`: each planted
  mistake is a changed line of it.
  """
  # RIGHTS and the planted mistake are one for the system
  use Demo.Case, async: false

  import ExUnit.CaptureIO
  import Phoenix.ConnTest, only: [get: 2]

  alias AshLiveVue.{Fuzz, Rights}
  alias AshLiveVue.Rights.Seen
  alias Lists.{Item, List, ListLive, ListsLive, LogLive}

  @table "test/ash_live_vue/lists_rights.txt"

  defmodule Plain do
    use Phoenix.LiveView
    use AshLiveVue

    data :titles, fn _ -> ["Milk"] end, on: [Lists.Item]

    def mount(_params, _session, socket), do: {:ok, AshLiveVue.load(socket)}
    def render(assigns), do: ~H"<p>{@titles}</p>"
  end

  setup %{conn: conn} do
    on_exit(&Lists.heal/0)
    [owner, member, stranger] = for name <- ~w(owner member stranger), do: Lists.user(name)
    home = Lists.new_list("Home", owner)
    theirs = Lists.new_list("Theirs", stranger)
    Lists.join(home, member)
    milk = Lists.item(home, "Milk")
    secret = Lists.item(theirs, "A present")

    open = fn _screen, person, path ->
      session = if person, do: %{"user" => person.id}, else: %{}
      conn |> Plug.Test.init_test_session(session) |> live(path)
    end

    opts = [
      people: [owner: owner, member: member, stranger: stranger, nobody: nil],
      records: [home: home, theirs: theirs, milk: milk, secret: secret],
      open: open,
      paths: %{ListsLive => "/lists", ListLive => "/lists/#{home.id}", LogLive => "/log"},
      acts: %{
        ListsLive => [],
        ListLive => [
          rename_list: %{id: home.id, title: "x"},
          add_item: %{listId: home.id, title: "x"},
          delete_item: %{id: milk.id}
        ],
        LogLive => [delete_item: %{id: milk.id}]
      }
    ]

    %{opts: opts, owner: owner, home: home, theirs: theirs, milk: milk, secret: secret}
  end

  defp failed(opts, path \\ @table),
    do: assert_raise(ExUnit.AssertionError, fn -> Rights.check!(path, opts) end).message

  defp planted(opts, mistake) do
    Lists.plant(mistake)
    failed(opts)
  end

  # the changed lines alone, with one space between the cells
  defp changed(text, sign) do
    for <<^sign::binary-size(2), line::binary>> <- String.split(text, "\n"),
        do: String.replace(line, ~r/ {2,}/, " | ")
  end

  defp only(opts, screen, change \\ & &1),
    do: Keyword.update!(opts, :acts, &%{screen => change.(&1[screen])})

  defp without(opts, name), do: Keyword.update!(opts, :records, &Keyword.delete(&1, name))

  test "the table of an application with nothing wrong", %{opts: opts} do
    assert Rights.check!(@table, opts) == :ok
  end

  describe "a planted mistake is red:" do
    test "the policy lets everybody read", %{opts: opts} do
      lines = opts |> planted(:open_policy) |> changed("+ ")
      assert "yes | yes | yes | no page | open /lists/home" in lines
      assert "yes | yes | yes | no page | open /lists/theirs" in lines
      assert "sees | sees | sees | no page | items, milk | {id, title}" in lines
    end

    test "the data is read without the rights", %{opts: opts} do
      lines = opts |> planted(:no_actor) |> changed("+ ")
      assert "sees | sees | no page | no page | items, secret | {id, title}" in lines
    end

    test "the screen forgets whose lists it shows", %{opts: opts} do
      text = planted(opts, :no_filter)
      assert "sees | - | - | no page | mine, home | {id, title}" in changed(text, "- ")
      assert "sees | sees | - | no page | mine, home | {id, title}" in changed(text, "+ ")
      refute text =~ "Lists.ListLive"
    end

    test "a field too many", %{opts: opts} do
      fields = "{id, owner.email, owner.hashed_password, title}"
      lines = opts |> planted(:extra_field) |> changed("+ ")
      assert "sees | sees | no page | no page | list, home | #{fields}" in lines
    end

    test "a page opens by the id of somebody else's list", %{opts: opts} do
      lines = opts |> planted(:open_address) |> changed("+ ")
      assert "yes | yes | yes | no page | open /lists/home" in lines
      assert "yes | yes | yes | no page | open /lists/theirs" in lines

      assert "sees | sees | sees | no page | list, theirs | {id, owner.email, title} | at /lists/theirs" in lines
    end

    test "an act takes the id of somebody else's list", %{opts: opts} do
      lines = opts |> planted(:any_list) |> changed("+ ")
      assert "yes | yes | yes | no page | add_item | Item.add(title, list_id)" in lines

      assert "yes | yes | yes | no page | add_item, listId: theirs | Item.add(title, list_id)" in lines
    end

    test "in what comes late: async data after another task, and a stream", %{opts: opts} do
      lines = opts |> planted(:late) |> changed("+ ")
      assert "sees | sees | sees | no page | log, secret | {id, title}" in lines
      assert "sees | sees | sees | no page | page, secret | {id, title}" in lines
    end
  end

  test "the same screens take everything, before and after their table", ctx do
    %{opts: opts, owner: owner} = ctx

    for screen <- [ListLive, LogLive] do
      open = fn -> opts[:open].(screen, owner, opts[:paths][screen]) end
      assert %{calls: %{act: %{delete_item: %{ok: ok}}}} = Fuzz.check!(open, runs: 5, seed: 1)
      assert ok > 0
      assert Rights.check!(@table, opts) == :ok
    end
  end

  test "a page that dies of somebody else's id: told apart from one that sends away", ctx do
    ExUnit.CaptureLog.capture_log(fn ->
      text = planted(ctx.opts, :dies)
      assert text =~ "stranger cannot open Lists.ListLive"
      assert "raises | raises | yes | no page | open /lists/theirs" in changed(text, "+ ")
    end)
  end

  describe "a table that would tell nothing is red:" do
    test "an address with an id and no other record to try", %{opts: opts} do
      text = opts |> without(:theirs) |> only(ListLive) |> failed()
      assert text =~ "the address of Lists.ListLive has the id of a record (id)"
      assert text =~ "add to records: a Lists.List of somebody else, beside home"

      text = opts |> without(:theirs) |> without(:home) |> only(ListLive) |> failed()
      assert text =~ "add to records: this one and one of somebody else"
    end

    test "the same, opened by a function that does not take the address", ctx do
      %{opts: opts, home: home} = ctx
      open = &opts[:open].(&1, &2, "/lists/#{home.id}")

      text =
        opts |> Keyword.delete(:paths) |> Keyword.put(:open, open) |> only(ListLive) |> failed()

      assert text =~ "Open it by its address:"
      assert text =~ ~s(paths: %{Lists.ListLive => ~p"/..."})
    end

    test "data that shows no record of the test", %{opts: opts} do
      text = opts |> without(:milk) |> without(:secret) |> only(ListLive) |> failed()

      assert text =~
               "data :items of Lists.ListLive shows records, and records: names none of them"

      assert changed(text, "+ ") |> Enum.any?(&(&1 =~ "items, unnamed | {id, title}"))
    end

    test "LiveVue does not tell what came after the first render", %{opts: opts} do
      Application.put_env(:live_vue, :track_client_props, false)
      assert opts |> only(LogLive) |> failed() =~ "config :live_vue, track_client_props: true"
    after
      Application.put_env(:live_vue, :track_client_props, true)
    end

    test "data on a page without a Vue component", %{conn: conn, opts: opts} do
      open = fn screen, _person -> live_isolated(conn, screen) end
      opts = opts |> Keyword.delete(:paths) |> Keyword.merge(open: open, acts: %{Plain => []})
      assert failed(opts) =~ "Plain has data and no Vue component on its page"
    end

    test "what is given is not right", %{opts: opts} do
      assert opts |> Keyword.put(:records, home: %{id: 1}) |> failed() =~ "home is none"
      assert opts |> Keyword.put(:open, fn _, _ -> :no end) |> failed() =~ "an open: of three"
      assert opts |> Keyword.put(:paths, %{}) |> failed() =~ "Lists.ListLive has no address"
    end
  end

  describe "the ids of others in an act" do
    test "a record of an example is not tried twice", ctx do
      %{opts: opts, home: home, theirs: theirs} = ctx

      acts = [
        rename_list: [own: %{id: home.id, title: "x"}, other: %{id: theirs.id, title: "x"}],
        add_item: fn _who -> %{listId: home.id, title: "x"} end,
        delete_item: %{id: ctx.milk.id}
      ]

      text = opts |> only(ListLive, fn _ -> acts end) |> failed()
      assert text =~ "rename_list, other"
      refute Enum.any?(changed(text, "+ "), &(&1 =~ "rename_list, id: theirs"))
      # an example that is a function gives the same line
      refute text =~ "add_item"
    end

    test "a rule of the action is no right", %{opts: opts} do
      lines = opts |> planted(:rule) |> changed("+ ")

      assert "invalid | invalid | invalid | no page | add_item, listId: theirs | Item.add(title, list_id)" in lines
    end
  end

  describe "a table from before records:" do
    @describetag :tmp_dir

    test "stays as it was, and says what is new when they are given", %{opts: opts, tmp_dir: dir} do
      path = Path.join(dir, "rights.txt")
      old = opts |> Keyword.delete(:records) |> only(ListLive)
      System.put_env("RIGHTS", "update")
      assert capture_io(fn -> Rights.check!(path, old) end) =~ "give records: too"
      System.delete_env("RIGHTS")

      assert "# Who may call which act (AshLiveVue.Rights), written by a test\n\nLists.ListLive\n" <>
               rest =
               File.read!(path)

      refute rest =~ "sees"
      assert Rights.check!(path, old) == :ok

      text = opts |> only(ListLive) |> failed(path)
      assert text =~ "With records: the table also tells what each person sees"
    after
      System.delete_env("RIGHTS")
    end
  end

  describe "a record in the props" do
    defp seen(props, records) do
      {:ok, known} = Seen.known(records)
      Seen.sightings(props, known)
    end

    setup %{home: home, milk: milk}, do: %{given: [home: home, milk: milk]}

    test "without its id, by a text of its own", %{given: given} do
      assert seen([{"rows", [%{"title" => "Milk", "n" => 1}]}], given) ==
               [{"rows", :milk, ["n", "title"]}]

      assert seen([{"titles", ["Milk", "Bread"]}], given) == [{"titles", :milk, []}]

      # beside another record: only that text is of this one
      assert seen([{"rows", [%{"id" => "x", "in" => "Home"}]}], given) ==
               [{"rows", :unnamed, ["id", "in"]}, {"rows.in", :home, []}]
    end

    test "by its id, as a value or a key; the id of another record is not that record", ctx do
      %{given: given, home: home, milk: milk} = ctx
      assert seen([{"open", milk.id}, {"listId", home.id}], given) == expected_ids()

      assert {"by.*", :milk, ["done"]} in seen([{"by", %{milk.id => %{"done" => true}}}], given)
    end

    defp expected_ids, do: [{"open", :milk, []}, {"listId", nil, []}]

    test "inside another; what has no id is a part of what is around it", ctx do
      %{given: given, home: home, milk: milk} = ctx
      item = %{"id" => milk.id, "by" => %{"email" => "a", "of" => [%{"x" => 1}]}}

      assert seen([{"lists", [%{"id" => home.id, "items" => [item]}]}], given) == [
               {"lists", :home, ["id", "items"]},
               {"lists.items", :milk, ["by.email", "by.of.x", "id"]}
             ]
    end

    test "numbers as ids: two resources with the same one are told apart by their texts" do
      given = [list: %List{id: 1, title: "Home"}, item: %Item{id: 1, title: "Milk"}]
      assert [{"items", :item, _}] = seen([{"items", [%{"id" => 1, "title" => "Milk"}]}], given)
      assert [{"count", nil, []}] = seen([{"count", 1}], given)
    end

    test "people who are given different fields have a line each" do
      pages = [a: [{"x", :milk, ["id", "note"]}], b: [{"x", :milk, ["id"]}], c: "no page"]

      assert Seen.rows(pages, [%{name: :milk}]) == [
               {["sees", "-", "no page"], "x, milk  {id, note}"},
               {["-", "sees", "no page"], "x, milk  {id}"}
             ]
    end
  end

  describe "every screen" do
    @about {Lists.AboutLive, "a text, the same for everybody"}

    defp unnamed(opts),
      do: assert_raise(ExUnit.AssertionError, fn -> Rights.every_screen!(opts) end).message

    test "is in a table, or has a reason not to be" do
      assert Rights.every_screen!(except: [@about]) == :ok
    end

    test "that is not: its name and what to write" do
      text = unnamed([])
      assert text =~ "Lists.AboutLive => []"
      assert text =~ "looked in #{@table}"
      assert text =~ ~s|every_screen!(except: [{Lists.AboutLive, "..."}])|
      refute text =~ "Lists.ListLive"
    end

    test "without any table: the examples of all acts" do
      text = unnamed(files: "test/none/*.txt")
      assert text =~ "there is no table in test/none/*.txt"
      assert text =~ "Lists.ListLive => [rename_list: %{id: ..., title: ...}, add_item: %{"
    end

    test "an exception that is none" do
      assert unnamed(except: [@about, {ListLive, "why"}]) =~ "Lists.ListLive, which is in a table"
      assert unnamed(except: [@about, {Lists.AbutLive, "why"}]) =~ "did you mean Lists.AboutLive?"
      assert unnamed(except: [{Lists.AboutLive, " "}]) =~ "gives no reason for Lists.AboutLive"
    end
  end
end
