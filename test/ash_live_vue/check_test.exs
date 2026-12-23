defmodule AshLiveVue.CheckTest do
  @moduledoc "What a wrong declaration says to the one who wrote it."
  use Demo.Case, async: true

  import ExUnit.CaptureLog

  alias AshLiveVue.{Check, Mistake}

  defmodule Doc do
    @moduledoc false
    use Ash.Resource, domain: Demo.Loose, authorizers: [Ash.Policy.Authorizer]

    actions do
      action :share, :string do
        argument :table_id, :uuid, allow_nil?: false
        argument :user_id, :uuid
        argument :secret, :string, public?: false
        run fn _, _ -> {:ok, "a"} end
      end

      action :fail, :string do
        argument :table_id, :uuid
        argument :full_name, :string
        argument :hidden, :string

        run fn _, _ ->
          {:error,
           Ash.Error.Action.InvalidArgument.exception(field: :full_name, message: "is taken")}
        end
      end

      action :closed do
        run fn _, _ -> :ok end
      end
    end

    policies do
      policy action([:share, :fail]) do
        authorize_if always()
      end

      policy action(:closed) do
        forbid_if always()
      end
    end
  end

  defmodule Wrong do
    @moduledoc false
    use Phoenix.LiveView
    use AshLiveVue

    data :rows, &__MODULE__.rows/2, on: [Doc, Tema], asinc: true
    data :late, &__MODULE__.late/1, loading: fn _ -> [] end
    state :page, 0, type: "number"
    state :rows, []
    run :tiles, &__MODULE__.tiles/1, ask_type: {:ts, "Ask", "@/lib/ask"}

    act :typo, Doc, :shaer
    act :lost, Dok, :share
    act :hidden, Doc, :share, hide: [:table_id]

    act :several, Doc, :share,
      add: &__MODULE__.late/1,
      hide: [:table_id, :usre_id, :secret],
      shwo: &__MODULE__.late/1

    act :silent, Doc, :closed, show: &__MODULE__.rows/2
    act :arity, Doc, :closed, then: &__MODULE__.late/1

    def rows(_, _), do: []
    def late(_), do: []
    def tiles(_), do: []
    def render(assigns), do: ~H""
  end

  defmodule Right do
    @moduledoc false
    use Phoenix.LiveView
    use AshLiveVue

    state :page, 0
    act :fail, Doc, :fail, hide: [:hidden]
    act :closed, Doc, :closed

    def mount(_, _, socket), do: {:ok, AshLiveVue.load(assign(socket, current_user: nil))}
    def render(assigns), do: ~H"{@page}"
  end

  import AshLiveVue.Test, only: [act: 3, set: 2]

  defp titles(screen), do: for(m <- Check.mistakes(screen), do: m.title)

  defp shown(part),
    do: Wrong |> Check.mistakes() |> Enum.find(&(&1.title =~ part)) |> Mistake.show()

  test "every mistake of a screen at once" do
    titles = titles(Wrong)

    for part <- [
          "the assign :rows is declared twice",
          "data :rows has an unknown option :asinc",
          "the loader of data :rows is a function of 2 arguments",
          "data :rows waits for changes of AshLiveVue.CheckTest.Doc, which tells of none",
          "data :rows waits for changes of Tema, there is no such module",
          "`loading:` of data :late is never used",
          "`type:` of state :page is no type",
          "`start:` of run :tiles is a function of 1 arguments",
          "`ask_type:` of run :tiles is never used",
          "act :typo calls AshLiveVue.CheckTest.Doc.shaer, there is no such action",
          "act :lost is of Dok, there is no such module",
          "act :hidden hides :table_id, which the action requires",
          "act :several has an unknown option :shwo",
          "act :several hides :usre_id, the action takes no such input",
          "act :several hides :secret, which no page sees",
          "the answer that `show:` of act :silent makes does not reach the page",
          "`then:` of act :arity is a function of 1 arguments"
        ] do
      assert Enum.any?(titles, &String.starts_with?(&1, part)), "no: #{part}"
    end

    assert length(titles) == 17
  end

  test "the place, the word, what would be right" do
    text = shown("hides :usre_id")
    assert [title, place, _, declared, _, line, under | rest] = String.split(text, "\n")
    assert title == "act :several hides :usre_id, the action takes no such input"
    assert place =~ ~r{ --> test/ash_live_vue/check_test.exs:\d+:\d+$}
    assert declared =~ "act :several, Doc, :share,"
    assert line =~ "hide: [:table_id, :usre_id, :secret],"
    {at, _} = :binary.match(line, ":usre_id")
    assert under |> String.trim_trailing() |> String.length() == at + String.length(":usre_id")
    assert String.trim(under) == "| " <> String.duplicate(" ", at - 5) <> "^^^^^^^^"

    assert Enum.map(rest, &String.trim/1) == [
             "= AshLiveVue.CheckTest.Doc.share takes :table_id, :user_id",
             "= help: did you mean :user_id?"
           ]

    assert shown("Doc.shaer") =~ "help: did you mean :share?"
    assert shown("unknown option :shwo") =~ "help: did you mean :show?"
    assert shown("which tells of none") =~ "use Ash.Resource, notifiers: [AshLiveVue.Notifier]"
  end

  test "a good screen has none" do
    assert Check.mistakes(Right) == []
  end

  test "a name declared twice does not compile, both places are named" do
    code = """
    defmodule AshLiveVue.CheckTest.Twice do
      use Phoenix.LiveView
      use AshLiveVue
      act :a, Demo.Team, :create
      act :a, Demo.Team, :update
      def render(assigns), do: assigns
    end
    """

    error = assert_raise CompileError, fn -> Code.compile_string(code, "lib/twice.ex") end
    assert Exception.message(error) =~ "lib/twice.ex:5"
    assert Exception.message(error) =~ "act :a is declared twice"
    assert Exception.message(error) =~ "first at lib/twice.ex:4"
  end

  describe "a call the screen cannot take" do
    setup %{conn: conn} do
      {:ok, view, _} = live_isolated(conn, Right)
      {:ok, view: view}
    end

    test "is refused in general words, the log says what the page sent", %{view: view} do
      log =
        capture_log(fn ->
          assert %{ok: false, code: "no_act", error: text} = act(view, :fail, %{fullNmae: "x"})
          refute text =~ "Nmae"
          assert %{ok: false, code: "no_act"} = act(view, :fail, %{hidden: "x"})
          assert %{ok: false, code: "no_act"} = act(view, :fial, %{})
          assert %{ok: true} = set(view, %{paeg: 1})
          assert %{ok: false, code: "invalid"} = set(view, %{page: "one"})
        end)

      assert log =~ ~s(the page sends "fullNmae" to act :fail)
      assert log =~ ~s(did you mean "fullName"?)
      assert log =~ "test/ash_live_vue/check_test.exs:"
      assert log =~ "the action takes it, but not from a page"
      assert log =~ ~s(the page calls act "fial")
      assert log =~ "did you mean :fail?"
      assert log =~ ~s(the page sets "paeg")
      assert log =~ "the page sets :page to a text"
      # what a person wrote is not for the log
      refute log =~ ~s("one")
      assert log =~ "its default is 0"
    end

    test "a refusal names the input it is about, as the page does", %{view: view} do
      assert %{ok: false, code: "invalid", field: "fullName"} = act(view, :fail, %{})
      assert %{ok: false, code: "invalid", field: "tableId"} = act(view, :fail, %{tableId: "?"})
      refute Map.has_key?(act(view, :closed, %{}), :field)
    end
  end

  test "an act refused by a policy: the check is in the debug log" do
    level = Logger.level()
    Logger.configure(level: :debug)
    on_exit(fn -> Logger.configure(level: level) end)

    log =
      capture_log(fn ->
        assert %{ok: false, code: "forbidden", error: "forbidden"} =
                 AshLiveVue.Act.run(Right.__ash_act__("closed"), %{}, %{current_user: nil})
      end)

    assert log =~ "act :closed (test/ash_live_vue/check_test.exs:"
    assert log =~ "is refused by a policy"
    assert log =~ "forbid if: always true"
  end
end
