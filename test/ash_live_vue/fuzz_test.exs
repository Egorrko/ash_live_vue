defmodule AshLiveVue.FuzzTest do
  @moduledoc "The test that presses everything: it finds each planted mistake and is silent without one."
  use Demo.Case, async: true

  alias AshLiveVue.Fuzz

  defmodule Thing do
    @moduledoc "A team with actions that go wrong."
    use Ash.Resource,
      domain: Demo.Loose,
      data_layer: AshPostgres.DataLayer,
      authorizers: [Ash.Policy.Authorizer],
      notifiers: [AshLiveVue.Notifier]

    postgres do
      table "teams"
      repo Demo.Repo
    end

    actions do
      default_accept [:name, :description]
      defaults [:read, :create, :update, :destroy]

      update :raises do
        accept []
        require_atomic? false
        change fn _, _ -> raise "planted" end
      end

      action :word, :string, run: fn _, _ -> {:ok, "word"} end
      action :wrong, :string, run: fn _, _ -> {:ok, nil} end
      action :slow, :string, run: fn _, _ -> {:ok, to_string(Process.sleep(2_000))} end

      action :fails, :string do
        run fn _, _ -> with {:ok, _} <- Demo.Repo.query("SELECT 1 / 0"), do: {:ok, ""} end
      end

      create :marked do
        accept [:name]
        argument :mark, :string, public?: true, allow_nil?: false, constraints: [max_length: 5]
        change set_attribute(:description, arg(:mark))
      end
    end

    policies do
      policy always() do
        authorize_if always()
      end
    end

    attributes do
      uuid_primary_key :id
      attribute :name, :string, public?: true, allow_nil?: false, constraints: [max_length: 20]
      attribute :description, :string, public?: true, constraints: [match: ~r/^[a-z-]+$/]
    end
  end

  defmodule Screen do
    @moduledoc "What the screens have in common."
    defmacro __using__(_) do
      quote do
        use Phoenix.LiveView
        use AshLiveVue
        alias AshLiveVue.FuzzTest.Thing

        def mount(_, _, socket),
          do: {:ok, socket |> assign(current_user: nil) |> AshLiveVue.load()}

        def render(var!(assigns)), do: ~H"<p>{inspect(@things)}</p>"

        def things(_) do
          with {:ok, things} <- Ash.read(Thing),
               do: {:ok, Enum.map(things, &%{id: &1.id, name: &1.name})}
        end

        defoverridable things: 1, render: 1, mount: 3
      end
    end
  end

  defmodule Runner do
    @behaviour AshLiveVue.Run
    def event(_), do: nil
    def release(_), do: :ok
  end

  defmodule Good do
    use Screen
    state :offset, 0, check: &(is_integer(&1) and &1 >= 0)
    state :word, ""
    data :things, &__MODULE__.things/1, on: [Thing, :offset]
    data :later, &__MODULE__.later/1, on: [:word], async: true

    run :long, &__MODULE__.start/2,
      runner: Runner,
      stop: true,
      ask: &__MODULE__.ask/3,
      show: &map_size/1

    run :typed, runner: Runner, ask: &__MODULE__.ask/3, ask_type: {:ts, "Ask", "@/lib/ask"}
    upload(:file, accept: ~w(.csv))

    act :create, Thing, :create
    act :marked, Thing, :marked
    act :rename, Thing, :update, instant: true
    act :rename_later, Thing, :update, async: true
    act :delete, Thing, :destroy
    act :leave, Thing, :create, then: &__MODULE__.away/2

    def mount(_, _, socket) do
      {:ok, socket |> assign(current_user: nil, later: nil) |> AshLiveVue.load()}
    end

    def later(%{word: word}), do: word
    def start(_, _), do: [{:a, {:ok, 1}, nil}]
    def ask(socket, keys, _options), do: AshLiveVue.rerun(socket, :long, keys)
    def away(_, socket), do: push_navigate(socket, to: "/away")
  end

  defmodule Raises do
    use Screen
    data :things, &__MODULE__.things/1, on: [Thing]
    act :create, Thing, :create
    act :raises, Thing, :raises
  end

  defmodule RaisesLater do
    use Screen
    data :things, &__MODULE__.things/1, on: [Thing]
    act :raises, Thing, :update, async: true, show: &__MODULE__.boom/2
    def boom(_, _), do: raise("planted")
  end

  defmodule Fails do
    use Screen
    data :things, &__MODULE__.things/1, on: [Thing]
    act :fails, Thing, :fails
  end

  defmodule Breaks do
    use Screen
    data :things, &__MODULE__.things/1, on: [Thing]
    act :wrong, Thing, :wrong
  end

  defmodule Slow do
    use Screen
    data :things, &__MODULE__.things/1, on: [Thing]
    act :slow, Thing, :slow
  end

  defmodule AnswersNil do
    use Screen
    data :things, &__MODULE__.things/1, on: [Thing]
    act :word, Thing, :word, show: &__MODULE__.none/2
    def none(_, _), do: nil
  end

  defmodule AnswersRecord do
    use Screen
    data :things, &__MODULE__.things/1, on: [Thing]
    act :create, Thing, :create, show: &__MODULE__.row/2, returns: {:ts, "Row", "@/lib/row"}
    def row(thing, _), do: thing
  end

  defmodule Full do
    @moduledoc "Dies when it has three things to show."
    use Screen
    data :things, &__MODULE__.things/1, on: [Thing]
    act :create, Thing, :create
    act :rename, Thing, :update
    def things(assigns), do: assigns |> super() |> few()
    defp few({:ok, [_, _, _ | _]}), do: raise("planted")
    defp few(things), do: things
  end

  defmodule Negative do
    use Screen
    state :offset, 0
    data :things, &__MODULE__.page/1, on: [Thing, :offset]
    def page(%{offset: n}) when n >= 0, do: []
  end

  defmodule Draws do
    use Screen
    data :things, &__MODULE__.things/1, on: [Thing]
    act :rename, Thing, :update
    def render(assigns), do: ~H"<p :for={t <- @things}>{drawn(t.name)}</p>"
    defp drawn("first"), do: "first"
    defp drawn(_), do: raise("planted")
  end

  # the database gives rows in any order
  defp things, do: Thing |> Ash.read!() |> Enum.sort_by(& &1.id)

  setup do
    thing = Ash.create!(Thing, %{name: "first"})
    %{thing: thing}
  end

  defp check(conn, screen, opts) do
    # a seed of its own: rare calls are found by some seeds only
    Fuzz.check!(fn -> live_isolated(conn, screen) end, Keyword.put_new(opts, :seed, 1))
  end

  defp fault(conn, screen, opts \\ []) do
    assert_raise(ExUnit.AssertionError, fn -> check(conn, screen, opts) end).message
  end

  defp steps(message), do: length(Regex.scan(~r/^  \d+\. /m, message))

  test "a screen without a mistake: silent, and every act has succeeded", %{conn: conn} do
    before = things()
    found = check(conn, Good, runs: 30)

    for name <- [:create, :marked, :rename, :rename_later, :delete, :leave],
        do: assert(%{act: %{^name => %{ok: ok}}} = found.calls, inspect(found)) && assert(ok > 0)

    acts = Map.values(found.calls.act)
    ok = acts |> Enum.map(& &1.ok) |> Enum.sum()
    assert ok > acts |> Enum.map(& &1.refused) |> Enum.sum()
    assert %{set: %{offset: _, word: _}, stop: %{long: _}, ask: %{long: _}} = found.calls
    assert %{cancel: %{act: _, file: _}, stray: _} = found.calls
    assert found.skipped == [:typed]

    # nothing of it stays: in the database, in the flags and the mailbox of the test
    assert things() == before
    assert Process.info(self(), :trap_exit) == {:trap_exit, false}
    refute_received {:EXIT, _, _}
    refute_received {_ref, {:reply, _}}
  end

  test "an act that raises", %{conn: conn} do
    message = fault(conn, Raises)
    assert message =~ "1. act :raises %{\"id\" =>"
    assert message =~ "(RuntimeError) planted"
    assert steps(message) == 1
  end

  test "one that raises in a task", %{conn: conn} do
    assert fault(conn, RaisesLater) =~ "(RuntimeError) planted"
  end

  test "a failure that the person hears of in general words only", %{conn: conn} do
    message = fault(conn, Fails)
    assert message =~ "act :fails"
    assert message =~ "division_by_zero"
    assert fault(conn, Breaks) =~ "allow_nil? is set to false"
  end

  test "an act without an answer in time", %{conn: conn} do
    assert fault(conn, Slow, timeout: 200) =~ "no answer in 200 ms"
  end

  test "an answer that is not what the client is promised", %{conn: conn} do
    assert fault(conn, AnswersNil) =~ "the answer is nil"
    assert fault(conn, AnswersRecord) =~ "the answer cannot be sent to the page"
  end

  test "a screen that dies of its data: the shortest way there", %{conn: conn} do
    message = fault(conn, Full)
    assert message =~ "the screen died"
    assert message =~ "planted"
    assert steps(message) == 2
    refute message =~ "act :rename"
  end

  test "a screen that dies of a state, or of its render", %{conn: conn} do
    assert fault(conn, Negative) =~ ~s(set %{"offset" => -1})
    assert fault(conn, Draws) =~ "act :rename"
  end

  test "a seed makes the same calls; what is left out is not called", %{conn: conn} do
    assert check(conn, Good, seed: 7, runs: 5) == check(conn, Good, seed: 7, runs: 5)
    assert check(conn, Good, seed: 7, runs: 5) != check(conn, Good, seed: 8, runs: 5)
    found = check(conn, Raises, except: [:raises])
    assert Map.keys(found.calls.act) == [:create]
    message = fault(conn, Full, seed: 3)
    assert message =~ "seed: 3"
    assert steps(fault(conn, Full, seed: 3)) == steps(message)
  end

  test "values of the application's own", %{conn: conn} do
    found = check(conn, Good, except: [:rename], values: %{typed: [%{"page" => 1}]})
    assert %{ask: %{typed: _}} = found.calls
    assert found.skipped == []
    assert %{ok: _} = check(conn, Negative, values: %{offset: [0, 5]}).calls.set.offset
  end

  test "a database that would keep what the acts do is refused", %{conn: conn} do
    defmodule Kept do
      def config, do: [pool: DBConnection.ConnectionPool]
    end

    assert_raise ArgumentError, ~r/sandbox/, fn -> check(conn, Good, repo: Kept) end
  end
end
