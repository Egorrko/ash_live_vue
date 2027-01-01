defmodule AshLiveVue.Fuzz do
  @moduledoc """
  A test that presses everything on a screen: random calls of its acts, states and runs, and after
  each a look whether the screen is still well.

      test "the screen of the lists takes anything", %{conn: conn, list: list} do
        AshLiveVue.Fuzz.check!(fn -> live(conn, ~p"/lists?list=\#{list.id}") end)
      end

  Nothing is described by hand: what may be called is what the screen declares, and the values come
  from the types, the constraints and the validations of the actions (`BothSides.Ash.form/3`).

  > #### The actions are really carried out {: .warning}
  >
  > A letter is sent, another service is called, a payment is made, as if a person had pressed it.
  > Stub them in the test, or leave the act out with `:except`. Only the database is put back:
  > what a resource in memory (`Ash.DataLayer.Ets`) was given stays for the next test.

  ## What it sends

  Each run opens the screen anew and makes a few steps. A step is an `act` (mostly), a `set` of a
  `state`, an `ask` or a `stop` of a `run`, a `cancel` of an act that has ended or of an upload, or
  something that the screen does not have. Three acts of four are right: every input by its rule, the
  id of a record of that resource that is on the screen now. In one of four a single thing is wrong:

    * an id that is gone, of a record that is not on the screen, of another resource, or no id at all
    * a text that is empty, blank or longer than allowed; a number outside its limits
    * a value of another kind, a required input left out, an input that the act does not have

  An act with `once: true` is called as the page does, sometimes twice: the second answer has to be
  the first one.

  ## What is a failure

  A refusal is not. These are:

    * the screen died, also of a read of its data or of its render after the step
    * an act raised, a task of the screen died, or anything else in the screen logged an error
    * an act failed and the page was given only the general words for it: an error of the database,
      say, that no constraint of the action prevented
    * no answer in `:timeout`
    * an answer that cannot be sent to the page (a record instead of a map), that is nil where the
      client is promised a value, or that is not what `AshLiveVue.Contract` knows of it

  The message has the seed, the shortest list of steps found that still fails so, and the reason.
  `mix test path:line --seed N` does the same again, as does `seed: N` in the call.

  ## Options

    * `:runs` (20), `:steps` (10) - how many times the screen is opened, and the steps of each
    * `:seed` - that of ExUnit when not given
    * `:except` - names of acts, states, runs and uploads to leave alone
    * `:values` - what the types do not tell: `%{invite: %{name: ["ann"]}}` for an input of an act,
      `%{offset: [0, 50]}` for a state (nothing else is set then), `%{tiles: [%{"page" => 1}]}` for
      the options of an ask
    * `:timeout` (5000) - ms for one step
    * `:repo` - the one of `config :ash_live_vue` when not given. It has to be in the sandbox of Ecto:
      each run ends with a return to a savepoint, so every run, and every try to shorten one, starts
      from what the test has made. `nil`: nothing is put back

  ## What it gives back

      %{
        seed: 1,
        steps: 200,
        calls: %{act: %{add_item: %{ok: 21, refused: 0, wrong: 9}}, set: %{...}},
        skipped: []
      }

  `ok` and `refused` are of the right calls; `wrong` are those made wrong on purpose, or with nothing
  on the screen to act on. Look at it once when you write the test: an act with no `ok` was not
  tested. Give the screen some records first, or `:values`. `skipped` are the runs that have an
  `:ask_type` and no `:values`: what they may be asked is not known.

  ## What it does not see

  Rights and meaning: an act that let a stranger in, or did the wrong thing, is a success here. The
  rights are for `AshLiveVue.Rights`, the meaning for tests by hand (`AshLiveVue.Test`). Nor does it
  see the browser, a `handle_event` of the screen's own, a file being uploaded, two people at once
  (`AshLiveVue.AtOnce` does), or an act cancelled while it runs.
  """
  import Phoenix.LiveViewTest, only: [render_async: 2, render_hook: 3]

  alias AshLiveVue.{Act, Checked}
  alias AshLiveVue.Fuzz.{Log, Step}
  alias Ecto.Adapters.SQL

  @savepoint "ash_live_vue_fuzz"
  @options [
    runs: 20,
    steps: 10,
    seed: nil,
    except: [],
    values: %{},
    timeout: 5_000,
    repo: :config
  ]

  @doc """
  Opens the screen with `open` (it returns what `live/2` does, or a view) and presses everything on
  it. Raises on the first failure.
  """
  @spec check!((-> term()), keyword()) :: map()
  def check!(open, opts \\ []) when is_function(open, 0) do
    opts = opts |> Keyword.validate!(@options) |> Map.new()
    seed = opts.seed || ExUnit.configuration()[:seed] || 0
    repo = if opts.repo == :config, do: AshLiveVue.config(:repo), else: opts.repo
    fuzz = Map.merge(opts, %{open: open, seed: seed, repo: sandboxed!(repo)})

    apart(fn ->
      steps = Enum.reduce(1..opts.runs//1, [], &run(fuzz, &1, &2))
      summary(fuzz, steps)
    end)
  end

  @doc false
  # what this changes in the process of the test is put back: its random numbers and its flag
  def apart(fun) do
    trap = Process.flag(:trap_exit, true)
    random = :rand.export_seed()
    log = Log.start()

    try do
      {result, _log} = ExUnit.CaptureLog.with_log([level: :error], fun)
      result
    after
      Log.stop(log)
      if random == :undefined, do: Process.delete(:rand_seed), else: :rand.seed(random)
      Process.flag(:trap_exit, trap)
      if not trap, do: forget_normal()
    end
  end

  # without the flag nobody hears that a linked task has ended well
  defp forget_normal do
    receive do
      {:EXIT, _pid, :normal} -> forget_normal()
    after
      0 -> :ok
    end
  end

  @doc false
  def sandboxed!(nil), do: nil

  def sandboxed!(repo) do
    if repo.config()[:pool] != SQL.Sandbox do
      raise ArgumentError,
            "#{inspect(repo)} is not in the sandbox of Ecto, what the acts do would stay in it: " <>
              "give it pool: Ecto.Adapters.SQL.Sandbox in the tests, or repo: nil to check!"
    end

    repo
  end

  defp run(fuzz, run, done) do
    case chain(fuzz, for(i <- 1..fuzz.steps//1, do: {run, i})) do
      {steps, nil} ->
        steps ++ done

      {steps, fault} ->
        raise ExUnit.AssertionError, message: report(fuzz, shorten(fuzz, steps, fault))
    end
  end

  ## one run

  # A step is given by its number, or as one made before. The same number makes the same call on the
  # same screen, and on another one a call that fits it.
  # Gives {steps, fault}, the last step first.
  defp chain(fuzz, given) do
    put_back(fuzz.repo, fn ->
      view = open!(fuzz)

      result =
        Enum.reduce_while(given, {[], nil}, fn one, {steps, nil} ->
          case step(fuzz, view, one) do
            {step, :ok} -> {:cont, {[step | steps], nil}}
            {step, :left} -> {:halt, {[step | steps], nil}}
            {step, fault} -> {:halt, {[step | steps], fault}}
          end
        end)

      close(view)
      # a fault anywhere makes the test red, and then nobody asks
      if match?({_steps, nil}, result), do: Checked.mark(:fuzz, view.module)
      result
    end)
  end

  @doc false
  def put_back(nil, fun), do: fun.()

  def put_back(repo, fun) do
    sql(repo, "SAVEPOINT")
    result = fun.()

    # a screen that hangs may have the connection still, and nothing runs after it
    if not match?({_steps, {:hung, _}}, result) do
      sql(repo, "ROLLBACK TO SAVEPOINT")
      sql(repo, "RELEASE SAVEPOINT")
    end

    result
  end

  # outside of the savepoint that the sandbox puts around each query: ours would end with it
  defp sql(repo, text),
    do: SQL.query!(repo, "#{text} #{@savepoint}", [], sandbox_subtransaction: false)

  @doc false
  def open!(fuzz) do
    view =
      case fuzz.open.() do
        {:ok, view, _html} -> view
        %Phoenix.LiveViewTest.View{} = view -> view
        other -> raise ArgumentError, "the screen did not open: #{inspect(other, limit: 10)}"
      end

    if not function_exported?(view.module, :__ash_screen__, 0),
      do: raise(ArgumentError, "#{inspect(view.module)} is not a screen of AshLiveVue")

    settled(view, fuzz.timeout)
    view
  end

  @doc false
  # A screen may read its data in a task, and a task that is done may start others: the `:async` data
  # after the one that loads the screen. A page that never rests (a clock) is taken as it is after a few.
  def settled(view, timeout, before \\ nil, left \\ 10) do
    case render_async(view, timeout) do
      html when is_binary(html) and html != before and left > 0 ->
        settled(view, timeout, html, left - 1)

      settled_or_left ->
        settled_or_left
    end
  end

  @doc false
  # first the link of the proxy to the test, then the screen, before its changes are put back
  def close(%{pid: pid, proxy: {ref, _topic, proxy}}) do
    unlink(proxy)
    stop(pid)
    stop(proxy)
    forget(ref)
  end

  defp stop(pid) do
    GenServer.stop(pid, {:shutdown, :closed}, 1_000)
  catch
    :exit, _ -> Process.exit(pid, :kill)
  end

  # no exit of it comes after this
  defp unlink(pid) do
    Process.unlink(pid)

    receive do
      {:EXIT, ^pid, _} -> :ok
    after
      0 -> :ok
    end
  end

  defp forget(ref) do
    receive do
      {^ref, _} -> forget(ref)
    after
      0 -> :ok
    end
  end

  ## one step

  # a step made before is sent as it was
  defp make(_fuzz, _view, %Step{} = step), do: Step.anew(step)

  defp make(fuzz, view, {run, i} = number) do
    # hashed: seeds that are neighbours begin with numbers alike
    :rand.seed(:exsss, :erlang.phash2({fuzz.seed, run, i}, 4_294_967_296))
    {:ok, socket} = Phoenix.LiveView.Debug.socket(view.pid)
    %{Step.new(view.module, socket, fuzz) | number: number}
  end

  defp step(fuzz, view, what) do
    step = make(fuzz, view, what)
    ref = Process.monitor(view.pid)
    pressed = view |> press(step, fuzz) |> cause(ref)
    Process.demonitor(ref, [:flush])

    case pressed do
      {:ok, reply} ->
        step = %{step | ok?: reply["ok"] == true}
        {step, logged(view) || wrong(step, reply) || again(view, step, reply, fuzz)}

      # only a success leads to another page
      :left ->
        {%{step | ok?: true}, logged(view) || :left}

      {:died, why} ->
        {step, {:died, "the screen died: " <> Exception.format_exit(why)}}

      fault ->
        {step, logged(view) || fault}
    end
  end

  defp logged(view), do: if(text = Log.of(view.pid), do: {:logged, text})

  @doc false
  # the answer as the page reads it
  def press(view, step, fuzz) do
    payload = step.payload |> Jason.encode!() |> Jason.decode!()

    pressed =
      within(fuzz.timeout, fn ->
        with html when is_binary(html) <- render_hook(view, "ash", payload),
             html when is_binary(html) <- render_async(view, fuzz.timeout),
             do: :ok
      end)

    with :ok <- pressed, {:ok, reply} <- reply(view), do: json(reply)
  end

  defp within(ms, fun) do
    task = Task.async(fn -> alive(fun) end)
    result = Task.yield(task, ms) || Task.shutdown(task, :brutal_kill)

    unlink(task.pid)

    case result do
      {:ok, result} -> result
      _ -> {:hung, "no answer in #{ms} ms"}
    end
  end

  defp alive(fun) do
    case fun.() do
      :ok -> :ok
      {:error, {kind, _to}} when kind in [:redirect, :live_redirect] -> :left
    end
  rescue
    error -> {:raised, Exception.format(:error, error, __STACKTRACE__)}
  catch
    :exit, reason -> {:died, reason}
  end

  # A screen that dies just before it is asked leaves "no process" to the one who asks: what it died
  # of comes to those who watch it.
  defp cause({:died, reason}, ref) do
    receive do
      {:DOWN, ^ref, :process, _pid, why} when why != :noproc -> {:died, why}
    after
      1_000 -> {:died, reason}
    end
  end

  defp cause(pressed, _ref), do: pressed

  defp reply(%{proxy: {ref, _, _}}) do
    receive do
      {^ref, {:reply, %{ok: true, later: id}}} -> done(ref, id)
      {^ref, {:reply, reply}} -> {:ok, reply}
    after
      0 -> {:silent, "the page got no answer"}
    end
  end

  # what an act with `async: true` answers when it is done
  defp done(ref, id) do
    receive do
      {^ref, {:push_event, "ash:done", %{id: ^id, reply: reply}}} -> {:ok, reply}
    after
      0 -> {:silent, "the page got no answer when the act was done"}
    end
  end

  defp json(reply) do
    {:ok, reply |> Phoenix.json_library().encode!() |> Jason.decode!()}
  rescue
    error -> {:answer, "the answer cannot be sent to the page: #{Exception.message(error)}"}
  end

  ## what is wrong with an answer

  defp wrong(%{act: %Act{} = act}, %{"ok" => true, "data" => nil}) do
    # of a type written by hand only the contract knows whether it may be nil
    promised? = not match?({:ts, _, _}, Act.returns(act)) and Act.returns(act) != nil

    if promised? and not Act.empty?(act),
      do: {:answer, "the answer is nil, the client of the page is promised a value"}
  end

  defp wrong(_step, %{"ok" => true}), do: nil

  defp wrong(_step, %{"ok" => false, "code" => code, "error" => error})
       when is_binary(code) and is_binary(error),
       do: nil

  defp wrong(_step, reply),
    do: {:answer, "neither a success nor a refusal with its words: #{inspect(reply)}"}

  # the page repeats a call that it got no answer for
  defp again(view, %{again?: true} = step, first, fuzz) do
    case press(view, step, fuzz) do
      {:ok, ^first} ->
        logged(view) || :ok

      {:ok, second} ->
        {:answer,
         "the same call is answered differently when repeated (once: true):\n" <>
           "  first  #{inspect(first)}\n  second #{inspect(second)}"}

      other ->
        other
    end
  end

  defp again(_view, _step, _first, _fuzz), do: :ok

  ## the failure

  # one that hangs would do so at every try
  defp shorten(_fuzz, steps, {:hung, _} = fault), do: {Enum.reverse(steps), fault}

  # the last step alone, or else each one before it is left out in turn
  defp shorten(fuzz, [last | before] = steps, fault) do
    before = Enum.reverse(before)
    same(fuzz, [], last, fault) || drop(fuzz, before, [], last, {Enum.reverse(steps), fault})
  end

  defp drop(_fuzz, [], _kept, _last, found), do: found

  defp drop(fuzz, [step | rest], kept, last, {_steps, fault} = found) do
    case same(fuzz, Enum.reverse(kept, rest), last, fault) do
      nil -> drop(fuzz, rest, [step | kept], last, found)
      shorter -> drop(fuzz, rest, kept, last, shorter)
    end
  end

  # As they were sent; that fails when one names a record that another run has made. Then by
  # their numbers.
  defp same(fuzz, before, %{kind: kind, name: name} = last, {what, _why}) do
    steps = before ++ [last]

    Enum.find_value([steps, Enum.map(steps, & &1.number)], fn steps ->
      case chain(fuzz, steps) do
        {[%{kind: ^kind, name: ^name} | _] = done, {^what, _} = fault}
        when length(done) == length(steps) ->
          {Enum.reverse(done), fault}

        _ ->
          nil
      end
    end)
  end

  defp report(fuzz, {steps, {_what, why}}) do
    lines =
      steps
      |> Enum.with_index(1)
      |> Enum.map_join("\n", fn {s, i} -> "  #{i}. #{Step.show(s)}" end)

    """
    the screen fails at the last of these steps:

    #{lines}

    #{String.slice(why, 0, 3_000)}

    the same again: mix test with --seed #{fuzz.seed}, or check!(open, seed: #{fuzz.seed})
    """
  end

  defp summary(fuzz, steps) do
    calls =
      for {kind, steps} <- Enum.group_by(steps, & &1.kind), into: %{} do
        {kind, steps |> Enum.group_by(& &1.name) |> Map.new(fn {name, s} -> {name, count(s)} end)}
      end

    skipped = steps |> Enum.flat_map(& &1.skipped) |> Enum.uniq()
    %{seed: fuzz.seed, steps: length(steps), calls: calls, skipped: skipped}
  end

  defp count(steps) do
    {right, wrong} = Enum.split_with(steps, &(&1.note == nil))
    ok = Enum.count(right, & &1.ok?)
    %{ok: ok, refused: length(right) - ok, wrong: length(wrong)}
  end
end
