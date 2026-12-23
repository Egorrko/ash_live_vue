defmodule AshLiveVue.ContractTest do
  @moduledoc "What an act answers, against the type its page was promised (`AshLiveVue.Contract`)."
  # the path of the contract is one for the application
  use Demo.Case, async: false

  @moduletag :tmp_dir

  defmodule Rows do
    use Ash.Resource, domain: Demo.Loose, authorizers: [Ash.Policy.Authorizer]

    actions do
      action :first, :string, allow_nil?: true, run: fn _, _ -> {:ok, nil} end
      action :sure, :string, run: fn _, _ -> {:ok, "a"} end
    end

    policies do
      policy always() do
        authorize_if always()
      end
    end
  end

  defmodule Runner do
    @behaviour AshLiveVue.Run
    def event(_), do: nil
    def release(_), do: :ok
  end

  defmodule Index do
    use Phoenix.LiveView
    # the client is not named as the module: its types are found by this name
    use AshLiveVue, name: "ListScreen"

    state :sort, nil, type: {:ts, "Sort", "@/lib/sort"}
    run(:tiles, runner: Runner, ask: &__MODULE__.tiles/3, ask_type: {:ts, "Ask", "@/lib/ask"})

    act :right, Rows, :sure, show: &__MODULE__.row/2, returns: {:ts, "Row", "@/lib/rows"}
    act :renamed, Rows, :sure, show: &__MODULE__.renamed/2, returns: {:ts, "Row", "@/lib/rows"}

    act :later, Rows, :sure,
      async: true,
      show: &__MODULE__.renamed/2,
      returns: {:ts, "Row", "@/lib/rows"}

    act :first, Rows, :first
    act :sure, Rows, :sure
    act :maybe, Rows, :sure, returns: {Ash.Type.UUID, allow_nil?: true}

    def mount(_, _, socket), do: {:ok, AshLiveVue.load(assign(socket, current_user: nil))}
    def row(name, _), do: %{name: name}
    def renamed(name, _), do: %{title: name}
    def tiles(socket, _keys, _options), do: socket
    def render(assigns), do: ~H"<p>{inspect(@sort)}</p>"
  end

  import AshLiveVue.Test, only: [act: 2, ask: 4, set: 2]

  # what live_vue_contract writes for the client of this screen
  defp object(props),
    do: %{"type" => "object", "properties" => props, "required" => Map.keys(props)}

  setup %{conn: conn, tmp_dir: dir} do
    Process.flag(:trap_exit, true)
    answer = &object(%{"data" => &1})
    row = object(%{"name" => %{"type" => "string"}})

    types = %{
      "ListScreenActs" =>
        object(%{"right" => answer.(row), "renamed" => answer.(row), "later" => answer.(row)}),
      "ListScreenState" => object(%{"sort" => object(%{"column" => %{"type" => "number"}})}),
      "ListScreenAsks" => object(%{"tiles" => object(%{"page" => %{"type" => "number"}})})
    }

    File.write!(
      Path.join(dir, "contract.types.json"),
      Jason.encode!(%{"types" => types, "$defs" => %{}})
    )

    Application.put_env(:live_vue_contract, :contract, Path.join(dir, "contract.json"))
    on_exit(fn -> Application.delete_env(:live_vue_contract, :contract) end)
    {:ok, view, _} = live_isolated(conn, Index)
    %{view: view}
  end

  defp died(fun) do
    ExUnit.CaptureLog.capture_log(fn -> assert catch_exit(fun.()) end)
  end

  test "an answer as promised passes, one with a renamed key raises", %{view: view} do
    assert %{ok: true, data: %{name: "a"}} = act(view, :right)
    log = died(fn -> act(view, :renamed) end)
    assert log =~ "the answer of act :renamed"
    assert log =~ "/name: missing required key"
  end

  test "an async answer too", %{view: view} do
    log =
      died(fn ->
        act(view, :later)
        render_async(view)
      end)

    assert log =~ "the answer of act :later"
  end

  test "the test that presses everything finds it too", %{conn: conn} do
    open = fn -> live_isolated(conn, Index) end
    failed = fn -> AshLiveVue.Fuzz.check!(open, seed: 1, except: [:later]) end
    assert assert_raise(ExUnit.AssertionError, failed).message =~ "the answer of act :renamed"
    assert %{skipped: [:tiles]} = AshLiveVue.Fuzz.check!(open, except: [:later, :renamed])
  end

  test "the options of an ask", %{view: view} do
    assert %{ok: true} = ask(view, :tiles, ["a"], %{"page" => 1})
    assert died(fn -> ask(view, :tiles, ["a"], %{"pge" => 1}) end) =~ "the ask of run :tiles"
  end

  test "a state the screen let through", %{view: view} do
    assert %{ok: true} = set(view, %{"sort" => %{"column" => 1}})
    assert died(fn -> set(view, %{"sort" => %{"col" => 1}}) end) =~ "the state :sort"
  end

  test "an answer that may be nil says so in the client" do
    {_name, client} = AshLiveVue.Gen.file(Index)
    assert client =~ "first: { input: Record<string, never>; data: string | null }"
    assert client =~ "sure: { input: Record<string, never>; data: string }"
    assert client =~ "maybe: { input: Record<string, never>; data: string | null }"
    assert client =~ "export type ListScreenAsks = { tiles: Ask }"
  end
end
