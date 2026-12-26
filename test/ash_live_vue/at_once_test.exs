defmodule AshLiveVue.AtOnceTest do
  @moduledoc "What two people at once get past is found every time, and what the database keeps is not."
  use Demo.Case, async: true

  alias AshLiveVue.AtOnce
  alias Tools.{Grant, Kept, Note, Tool}

  defmodule Screen do
    @moduledoc "What the screens have in common."
    defmacro __using__(_) do
      quote do
        use Phoenix.LiveView
        use AshLiveVue
        alias Tools.{Grant, Kept, Note, Tool}

        data :tools, &__MODULE__.tools/1, on: [Tool]

        def mount(_, %{"who" => who}, socket),
          do: {:ok, socket |> assign(current_user: who) |> AshLiveVue.load()}

        def render(var!(assigns)), do: ~H"<p>{inspect(@tools)}</p>"

        def tools(_) do
          with {:ok, tools} <- Ash.read(Tool),
               do:
                 {:ok, tools |> Enum.sort_by(& &1.name) |> Enum.map(&%{id: &1.id, name: &1.name})}
        end
      end
    end
  end

  defmodule Loose do
    use Screen
    act :grant, Grant, :grant
    act :take, Tool, :take
    act :add_of_five, Note, :add_of_five
  end

  defmodule Strict do
    use Screen
    act :grant, Kept, :grant
    act :take_if_free, Tool, :take_if_free
    act :take_locked, Tool, :take_locked
    act :add_of_five, Note, :add_of_five_locked
    act :add, Note, :add
    act :give_back, Tool, :give_back
    act :create, Tool, :create
    act :delete, Tool, :destroy
  end

  defmodule Options do
    use Screen
    act :loose, Grant, :grant, once: true, add: &%{tool_id: hd(&1.tools).id}, hide: [:tool_id]
    act :strict, Kept, :grant, once: true, add: &%{tool_id: hd(&1.tools).id}, hide: [:tool_id]
    act :take, Tool, :take, instant: true
    act :add, Note, :add, once: true
    act :add_later, Note, :add, async: true
  end

  defmodule Slow do
    use Screen
    act :slow, Tool, :slow
  end

  setup do
    tool = Tools.tool()
    # so a notification would come here
    assert_received {:told, Tool}
    %{tool: tool, who: person()}
  end

  defp check(ctx, screen, opts \\ []) do
    AtOnce.check!(
      fn -> live_isolated(ctx.conn, screen, session: %{"who" => ctx.who}) end,
      Keyword.put_new(opts, :migrations, Demo.migrations())
    )
  end

  defp fault(ctx, screen, opts \\ []),
    do: assert_raise(ExUnit.AssertionError, fn -> check(ctx, screen, opts) end).message

  # of what the acts did, or of the check itself
  defp heard do
    receive do
      {:plug_conn, :sent} -> heard()
      {_ref, {200, _headers, _page}} -> heard()
      other -> [other | heard()]
    after
      0 -> []
    end
  end

  # what is in the database for all: this test and those beside it are in transactions of their own
  defp committed do
    config = Repo.config() |> Keyword.take([:hostname, :port, :username, :password, :database])
    {:ok, pid} = Postgrex.start_link(config)

    for table <- ~w(tools_tools tools_grants tools_kept tools_notes),
        do: Postgrex.query!(pid, "SELECT count(*) FROM #{table}", []).rows
  end

  test "looked first, wrote later: each such act is named, with what to do", ctx do
    before = committed()
    message = fault(ctx, Loose)

    assert message =~ "act :grant (Grant.grant) with %{"
    assert message =~ ~s("toolId" => "#{ctx.tool.id}")
    assert message =~ "act :take (Tool.take) with %{"

    for refusal <- [
          "1 of 8 carried out, then \"The tool is taken\"",
          "5 of 8 carried out, then \"Five no"
        ],
        do: assert(message =~ "one after another: #{refusal}")

    assert message =~ "at once:           8 of 8 carried out"
    assert message =~ "an identity (`where:`"
    assert message =~ "change filter(expr("

    # nothing of it is seen here, or by others
    assert Ash.read!(Grant) == []
    assert Ash.read!(Note) == []
    assert Ash.get!(Tool, ctx.tool.id).status == :free
    assert committed() == before
    assert heard() == []
  end

  test "a record of a parent that is emptied before it", ctx do
    %{rows: [[box]]} =
      Repo.query!("INSERT INTO tools_boxes (name) VALUES ('red') RETURNING id")

    Repo.query!("UPDATE tools_tools SET box_id = $1", [box])

    assert %{calls: %{take_if_free: %{in_turn: 1, at_once: 1}}} =
             check(ctx, Strict, except: [:create, :delete])
  end

  test "what the database keeps, and what may be repeated, is no failure", ctx do
    found = check(ctx, Strict)
    one = %{in_turn: 1, at_once: 1}
    all = %{in_turn: 8, at_once: 8}

    assert found == %{
             untested: %{},
             calls: %{
               grant: one,
               take_if_free: one,
               take_locked: one,
               delete: one,
               add_of_five: %{in_turn: 5, at_once: 5},
               add: all,
               give_back: all,
               create: all
             }
           }

    assert Process.info(self(), :trap_exit) == {:trap_exit, false}
    assert heard() == []
  end

  test "acts with once:, add:, instant: and async:; nobody is told of what they did", ctx do
    for resource <- [Tool, Grant, Kept, Note],
        do: Phoenix.PubSub.subscribe(Demo.PubSub, "ash_live_vue:#{inspect(resource)}")

    message = fault(ctx, Options)
    assert message =~ "act :loose (Grant.grant)"
    assert message =~ "act :take (Tool.take)"
    refute message =~ "act :strict"
    refute message =~ "act :add"

    found = check(ctx, Options, except: [:loose, :take])
    all = %{in_turn: 8, at_once: 8}
    assert found.calls == %{strict: %{in_turn: 1, at_once: 1}, add: all, add_later: all}
    assert heard() == []
  end

  test "an act that nobody gets through is said to be untested", ctx do
    Ash.update!(ctx.tool, %{}, action: :take)
    assert_received {:told, Tool}
    assert %{take_if_free: _, take_locked: "The tool is taken"} = check(ctx, Strict).untested

    message = fault(ctx, Loose, except: [:grant, :add_of_five])
    assert message =~ "nothing was tested"
    assert message =~ ":take: The tool is taken"
  end

  test "calls that do not end", ctx do
    # each takes 300 ms and has a lock that the others wait for
    assert fault(ctx, Slow, timeout: 1_000, times: 5) =~
             "5 calls at once of act :slow did not end in 1000 ms"

    assert fault(ctx, Slow, timeout: 100) =~ "one call of act :slow did not end in 100 ms"
    assert check(ctx, Loose, except: [:grant, :take, :add_of_five]).calls == %{}
  end

  test "migrations that do not make the database of the tests are refused", ctx do
    Repo.query!("CREATE UNIQUE INDEX only_here ON tools_grants (tool_id)")
    error = assert_raise RuntimeError, fn -> check(ctx, Loose) end
    assert error.message =~ "CREATE UNIQUE INDEX only_here"
  end
end
