defmodule AshLiveVue.AtOnce do
  @moduledoc """
  A test that finds the acts of a screen that two people pressing at once carry out twice.

      test "nothing on the screen of the tools happens twice", %{conn: conn, tool: tool} do
        AshLiveVue.AtOnce.check!(fn -> live(conn, ~p"/tools") end)
      end

  Nothing is described by hand. The same call is made eight times one after another, then eight
  times at once, both from what the test has made. The first shows what the rule is: if only one call
  of eight gets through in turn, only one may at once. More got through - the action looks whether it
  may and writes later, and all have looked before the first has written:

      act :grant (Grant.grant) with %{"person" => "ann", "toolId" => "0197..."}
        one after another: 1 of 8 carried out, then "The tool is taken"
        at once:           8 of 8 carried out

  An act that may be repeated (a comment is added) gets through eight times both ways, and that is
  no failure.

  > #### The actions are really carried out {: .warning}
  >
  > And up to 50 times each: a letter that an action sends itself, a call of another service. Stub
  > them in the test, or leave the act out with `:except`. What goes through the database is not sent:
  > a job of Oban is written where no queue looks, a notification of Ash is dropped, and no other
  > screen hears of a change.

  ## Where it happens

  The sandbox of Ecto gives a test one connection, and on one connection nothing happens at once. So
  the calls are made in a second database, `<database of the tests>_at_once`, by transactions that do
  commit. It is made by the migrations when it is not there or its tables differ, which takes as long
  as they do; it stays for the next time, emptied. The rows that the test sees are copied there, and
  the screen itself is opened in the sandbox as ever. The database of the tests is only read, so the
  tests beside this one may be `async: true`, and a run that is killed leaves nothing in it: the rows
  it leaves in the second one are deleted by the next run.

  Nor is it a matter of luck: after each query a call waits for the others to have made theirs, or to
  wait for a lock.

  The role of the tests has to be a superuser, as `postgres` is: it makes a database, and fills it
  with the foreign keys off.

  ## What to do about a failure

  A check of what was read before cannot help, in a validation, a policy or a `before_action`: let the
  database decide. (A validation that Ash writes into the `UPDATE` itself, as `attribute_equals` of an
  atomic action, is decided by the database too.)

    * one row of a kind (a tool is given to one at a time): an identity, with `where:` for a part of
      the rows, so a unique index:

          identity :one_open, [:tool_id], where: expr(is_nil(returned_at)), message: "is taken"
          # postgres do: identity_wheres_to_sql one_open: "returned_at IS NULL"

    * a record goes from one state to another: the condition in the update itself,
      `change filter(expr(status == :free))`
    * a number of rows (five at most), a sum: lock the record they belong to before counting, in a
      `before_action`: `Ash.get!(Tool, id, lock: :for_update, authorize?: false)`

  ## Options

    * `:except` - names of acts to leave alone
    * `:values` - what the types do not tell, as in `AshLiveVue.Fuzz`: `%{grant: %{person: ["ann"]}}`
    * `:times` (8) - how many calls. More than a limit that an action keeps, or it is not reached
    * `:migrations` - what `Ecto.Migrator.run/4` takes, when not the migrations of the repo
    * `:timeout` (10000) - ms for one call alone, and for the calls at once together
    * `:repo` - the one of `config :ash_live_vue` when not given, in the sandbox of Ecto

  ## What it gives back

      %{
        calls: %{grant: %{in_turn: 1, at_once: 1}, give_back: %{in_turn: 8, at_once: 8}},
        untested: %{pay: "The card is refused"}
      }

  Look at it once when you write the test. `untested`: no call of it got through even alone, and what
  it answered; give the screen a record that it may be done to, or `:values`. `in_turn: 8` of what should happen once (a tool
  is given back, and again) is no race, but a rule that the action does not have.

  ## What it does not see

    * two calls that differ: the same tool given to two people, if giving it to one twice is refused;
      an act against another act
    * an act that answers ok every time and loses a change: two add one to a number that they have read
    * a rule that is kept nowhere: twice in turn is as good as twice at once
    * what an action does in a process that it starts itself, in another repo, or outside a database
    * `then:`, and an act that takes a file

  Up to three inputs of each act are tried, made in the same way every time.
  """
  alias AshLiveVue.{Act, Fuzz, Notifier}
  alias AshLiveVue.AtOnce.{Copy, Gate}
  alias AshLiveVue.Fuzz.{Records, Step}

  @options [
    except: [],
    values: %{},
    times: 8,
    timeout: 10_000,
    repo: :config,
    migrations: nil
  ]

  # inputs that got through alone, of so many tried
  @inputs 3
  @tries 20

  @doc """
  Opens the screen with `open` (it returns what `live/2` does, or a view) and calls each of its acts
  in turn and at once. Raises when more calls got through at once.
  """
  @spec check!((-> term()), keyword()) :: map()
  def check!(open, opts \\ []) when is_function(open, 0) do
    opts = opts |> Keyword.validate!(@options) |> Map.new()
    repo = if opts.repo == :config, do: AshLiveVue.config(:repo), else: opts.repo
    repo = Fuzz.sandboxed!(repo) || raise ArgumentError, "set `config :ash_live_vue, repo:`"

    found =
      Fuzz.apart(fn ->
        # an error leaves through here too, and the database is as it was
        Fuzz.put_back(repo, fn ->
          try do
            {:ok, screen(repo, Map.put(opts, :open, open))}
          rescue
            error -> {:raised, error, __STACKTRACE__}
          end
        end)
      end)

    case found do
      {:ok, acts} -> summary(acts)
      {:raised, error, stack} -> reraise(error, stack)
    end
  end

  defp screen(repo, opts) do
    view = Fuzz.open!(opts)
    {:ok, %{assigns: assigns}} = Phoenix.LiveView.Debug.socket(view.pid)
    seen = Records.seen(view.module, assigns)
    Fuzz.close(view)

    acts =
      for name <- view.module.__ash_screen__().acts,
          name not in opts.except,
          do: view.module.__ash_act__(to_string(name))

    # one more than the calls: for the one who looks at the locks
    Copy.with(repo, opts.times + 1, opts.migrations, fn copy ->
      Copy.reset(copy)
      gate = Gate.open()

      try do
        all = Map.merge(opts, %{copy: copy, assigns: assigns, seen: seen})
        for act <- acts, do: {act, act(act, all)}
      after
        Gate.close(gate)
      end
    end)
  end

  # what came of the inputs that got through alone, or why none did
  defp act(act, all) do
    tried =
      Enum.reduce_while(1..@tries, %{}, fn i, tried ->
        :rand.seed(:exsss, :erlang.phash2({act.name, i}, 4_294_967_296))
        input = Step.input(act, all.seen, all)

        cond do
          input == nil -> {:halt, tried}
          is_map_key(tried, input) -> {:cont, tried}
          length(through(tried)) == @inputs -> {:halt, tried}
          true -> {:cont, Map.put(tried, input, compare(act, input, all))}
        end
      end)

    case {through(tried), Map.values(tried)} do
      {[_ | _] = found, _} -> found
      {[], [{:refused, why} | _]} -> why
      {[], []} -> "the screen has no record that it may be done to"
    end
  end

  defp through(tried), do: for({_input, %{} = found} <- tried, do: found)

  defp compare(act, input, %{copy: copy, times: times} = all) do
    call = fn -> call(act, input, all) end
    alone = fn -> call |> alone(all.timeout) |> ended!("one call of", act, input, all) end
    first = alone.()

    in_turn = if ok?(first), do: [first | for(_ <- 2..times//1, do: alone.())]
    Copy.reset(copy)

    if in_turn == nil do
      {:refused, refusal(first)}
    else
      at_once =
        copy
        |> Gate.run(List.duplicate(call, times), all.timeout)
        |> ended!("#{times} calls at once of", act, input, all)

      Copy.reset(copy)

      %{
        input: input,
        times: times,
        in_turn: Enum.count(in_turn, &ok?/1),
        at_once: Enum.count(at_once, &ok?/1),
        refusal: Enum.find_value(in_turn, &refusal/1)
      }
    end
  end

  defp alone(call, timeout) do
    task = Task.async(call)

    case Task.yield(task, timeout) || Task.shutdown(task, :brutal_kill) do
      {:ok, reply} -> reply
      {:exit, why} -> {:died, why}
      nil -> :timeout
    end
  end

  defp ended!(:timeout, what, act, input, all) do
    raise ExUnit.AssertionError,
      message:
        "#{what} act #{inspect(act.name)} did not end in #{all.timeout} ms, with #{show(input)}"
  end

  defp ended!(done, _what, _act, _input, _all), do: done

  # in a process of its own, as another person's
  defp call(act, input, %{copy: copy, assigns: assigns}) do
    copy.repo.put_dynamic_repo(copy.pid)
    # as inside `Ash.transact`: what is to be announced waits, and is gone with the process
    Process.put(:ash_started_transaction?, true)
    Process.put(Notifier, [])

    once =
      if act.opts[:once],
        do: %{"id" => Ecto.UUID.generate(), "left" => 60_000, "who" => Act.owner(assigns)}

    # as over the wire
    Act.run(act, input |> Jason.encode!() |> Jason.decode!(), assigns, once)
  end

  defp ok?(%{ok: ok?}), do: ok?
  defp ok?({:died, _why}), do: false

  defp refusal(%{ok: false, error: text}), do: text
  defp refusal({:died, why}), do: Exception.format_exit(why)
  defp refusal(_reply), do: nil

  ## what is said

  defp summary(acts) do
    races = for {act, [_ | _] = found} <- acts, race = Enum.find(found, &race?/1), do: {act, race}
    if races != [], do: raise(ExUnit.AssertionError, message: report(races))

    calls =
      for {act, [_ | _] = found} <- acts, into: %{} do
        {act.name, found |> Enum.min_by(& &1.in_turn) |> Map.take([:in_turn, :at_once])}
      end

    untested = for {act, why} when is_binary(why) <- acts, into: %{}, do: {act.name, why}

    if calls == %{} and untested != %{} do
      raise ExUnit.AssertionError,
        message:
          "nothing was tested, no act got through even alone. Give the screen records that this " <>
            "person may act on, or `values:`\n\n" <>
            Enum.map_join(untested, "\n", fn {name, why} -> "  #{inspect(name)}: #{why}" end)
    end

    %{calls: calls, untested: untested}
  end

  defp race?(%{in_turn: in_turn, at_once: at_once}), do: at_once > in_turn

  defp report(races) do
    """
    more calls get through at once than one after another:

    #{Enum.map_join(races, "\n", &race/1)}
    The action looks whether it may and writes later: at once all look before the first has written. \
    A check of what was read before cannot prevent it, let the database decide:

      * one row of a kind: an identity (`where:` for a part of the rows), so a unique index
      * a record goes to another state: the condition in the update, `change filter(expr(status == :free))`
      * a number of rows or a sum: lock the record they belong to, then count, both in a `before_action`

    See "What to do about a failure" in AshLiveVue.AtOnce.
    """
  end

  defp race({act, race}) do
    action = "#{act.resource |> Module.split() |> List.last()}.#{act.action}"

    """
      act #{inspect(act.name)} (#{action}) with #{show(race.input)}
        one after another: #{race.in_turn} of #{race.times} carried out, then #{inspect(race.refusal)}
        at once:           #{race.at_once} of #{race.times} carried out
    """
  end

  defp show(input), do: inspect(input, printable_limit: 120, limit: 20)
end
