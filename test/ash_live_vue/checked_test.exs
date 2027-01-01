defmodule AshLiveVue.CheckedTest do
  @moduledoc "A screen that no test has put through the checks is named, with what is missing."
  use Demo.Case, async: false

  import Phoenix.ConnTest, only: [get: 2]

  alias AshLiveVue.{AtOnce, Checked, Fuzz, Rights}
  alias Lists.{AboutLive, ListLive, ListsLive, LogLive}

  @all [:rights, :at_once, :fuzz]

  setup do
    folder = Path.join(System.tmp_dir!(), "alv_checked_#{System.unique_integer([:positive])}")
    File.mkdir_p!(folder)
    on_exit(fn -> File.rm_rf!(folder) end)

    %{
      folder: folder,
      rest: for(s <- Rights.Screens.screens(:ash_live_vue), do: {s, @all, "here"})
    }
  end

  defp marked(folder, checks, screen),
    do: for(c <- checks, do: File.write!(Path.join(folder, "#{c} #{inspect(screen)}"), ""))

  defp but(rest, screens), do: Enum.reject(rest, &(elem(&1, 0) in screens))

  test "a screen without them is named, one with nothing to press has its rights alone", ctx do
    left = [ListLive, ListsLive, AboutLive]
    marked(ctx.folder, [:rights, :fuzz], ListLive)

    assert {[text], _} = Checked.problems(:ash_live_vue, but(ctx.rest, left), ctx.folder)
    assert text =~ ~r/Lists.ListLive: AshLiveVue.AtOnce.check!\n/
    assert text =~ ~r/Lists.ListsLive: AshLiveVue.Rights.check!\n/
    assert text =~ ~r/Lists.AboutLive: AshLiveVue.Rights.check!\n/
    assert text =~ "config :ash_live_vue, unchecked: [{Lists."

    marked(ctx.folder, @all, ListLive)
    for screen <- [ListsLive, AboutLive], do: marked(ctx.folder, [:rights], screen)
    assert {[], count} = Checked.problems(:ash_live_vue, but(ctx.rest, left), ctx.folder)
    assert count == length(ctx.rest)
  end

  test "an exception says why, and is for a screen that is there and unchecked", ctx do
    marked(ctx.folder, [:fuzz], LogLive)

    for {wrong, said} <- [
          {{LogLive, @all, " "}, "gives no reason for Lists.LogLive"},
          {{LogLive, @all, "why"}, "names :fuzz of Lists.LogLive, and a test does check it"},
          {{LogLive, [:fuz], "why"}, "names :fuz, there are"},
          {{Lists.LoggLive, @all, "why"}, "Lists.LoggLive, which is no screen here"}
        ] do
      except = [wrong | but(ctx.rest, [LogLive])]
      assert {[text | _], _} = Checked.problems(:ash_live_vue, except, ctx.folder)
      assert text =~ said
    end
  end

  test "each check leaves its mark when it has passed, and not before", %{conn: conn} do
    user = Lists.user("owner")
    milk = "Home" |> Lists.new_list(user) |> Lists.item("Milk")
    conn = Plug.Test.init_test_session(conn, %{"user" => user.id})
    open = fn -> live(conn, "/log") end
    marks = for check <- @all, do: Path.join(Checked.folder(), "#{check} Lists.LogLive")
    Enum.each(marks, &File.rm/1)
    table = Path.join(System.tmp_dir!(), "alv_#{System.unique_integer([:positive])}.txt")

    rights = [
      people: [owner: user],
      open: fn _, _ -> open.() end,
      acts: %{LogLive => [delete_item: %{id: milk.id}]}
    ]

    assert_raise ExUnit.AssertionError, fn -> Rights.check!(table, rights) end
    assert Enum.map(marks, &File.exists?/1) == [false, false, false]

    File.write!(
      table,
      "# Who may call which act (AshLiveVue.Rights), written by a test\n\n" <>
        "Lists.LogLive\nowner\nyes      delete_item  Item.destroy(id)\n"
    )

    assert Rights.check!(table, rights) == :ok
    AtOnce.check!(open, migrations: Demo.migrations())
    Fuzz.check!(open, runs: 2)
    assert Enum.map(marks, &File.exists?/1) == [true, true, true]
  after
    for file <- Path.wildcard(Path.join(System.tmp_dir!(), "alv_*.txt")), do: File.rm(file)
  end
end
