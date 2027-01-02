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

  ## Two different edits

  Then two calls at once that differ in one input: one record, two titles. Either one of them is
  refused, or what both have written is there. Where both were told "saved" and one of the edits is
  gone, the test fails:

      act :rename (Tool.rename): both are told it is saved, and the first is lost in tools.name
        %{"id" => "0197...", "name" => "drill"}
        %{"id" => "0197...", "name" => "saw"}

  The same for two inputs that may be left out, a call with the one and a call with the other: an act
  that reads a document, changes a part and writes it whole loses one of them.

  An act that a page gives to `useEdit` sends what each field was, and the second is refused: those
  fields are left out here. They are found by the text `useEdit(act.rename` in the files of `:pages`, or
  `act.rename(..., { was: ... })`; a file that takes only another screen from `screens/` is not asked.
  An input that is true or false is a switch, and is left out too.

  Where the last one is to win (a status that anybody sets), say so and why:

      AshLiveVue.AtOnce.check!(open, last_wins: [set_status: "the last word is the right one"])

  It stands for every input of the act, so look at all of them before you write it. It holds for one input with two values. Two different inputs, one of which is lost, are never
  meant so.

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

  A lost edit: `useEdit` in the page; a condition on what was read, `change filter(expr(version == ^arg(:version)))`;
  or `change get_and_lock_for_update()` before a part of a document is changed and written back whole.

  ## Options

    * `:except` - names of acts to leave alone
    * `:last_wins` - act -> why the last of two edits may write over the first
    * `:pages` - the folder of the Vue files, that of `ash_live_vue: [out: ...]` when not given
    * `:values` - what the types do not tell, as in `AshLiveVue.Fuzz`: `%{grant: %{person: ["ann"]}}`
    * `:times` (8) - how many calls. More than a limit that an action keeps, or it is not reached
    * `:migrations` - what `Ecto.Migrator.run/4` takes, when not the migrations of the repo
    * `:timeout` (10000) - ms for one call alone, and for the calls at once together
    * `:repo` - the one of `config :ash_live_vue` when not given, in the sandbox of Ecto

  ## What it gives back

      %{
        calls: %{grant: %{in_turn: 1, at_once: 1}, give_back: %{in_turn: 8, at_once: 8}},
        edits: %{grant: ["person"]},
        untested: %{pay: "The card is refused"}
      }

  Look at it once when you write the test. `untested`: no call of it got through even alone, and what
  it answered; give the screen a record that it may be done to, or `:values`. `in_turn: 8` of what should happen once (a tool
  is given back, and again) is no race, but a rule that the action does not have. `edits`: the inputs
  of which two values were tried at once (`"title + text"`: the one in one call, the other in the other).

  Two numbers of which the larger is kept (the highest bid) look like a lost edit and are none: `:last_wins`.

  ## What it does not see

    * an act against another act: a title by the one, the text of the same document by the other
    * a lost edit of which a table of versions keeps a copy in the same row as the other
    * a lost edit in a column that is another at every call (a random text in a document, an encrypted one),
      and in rows that an act deletes
    * two that add the same to a number they have read: only different amounts tell
    * a page that calls an act past its `useEdit`
    * a rule that is kept nowhere: twice in turn is as good as twice at once
    * what an action does in a process that it starts itself, in another repo, or outside a database
    * `then:`, and an act that takes a file

  Up to three inputs of each act are tried, made in the same way every time.
  """
  alias AshLiveVue.{Act, Checked, Fuzz, Gen, Mistake, Notifier, Was}
  alias AshLiveVue.AtOnce.{Copy, Edits, Gate}
  alias AshLiveVue.Fuzz.{Records, Step}

  @options [
    except: [],
    values: %{},
    times: 8,
    timeout: 10_000,
    repo: :config,
    migrations: nil,
    last_wins: [],
    pages: nil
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
      {:ok, {screen, acts}} ->
        told = summary(acts)
        Checked.mark(:at_once, screen)
        told

      {:raised, error, stack} ->
        reraise(error, stack)
    end
  end

  defp screen(repo, opts) do
    view = Fuzz.open!(opts)
    {:ok, %{assigns: assigns}} = Phoenix.LiveView.Debug.socket(view.pid)
    seen = Records.seen(view.module, assigns)
    Fuzz.close(view)

    names = view.module.__ash_screen__().acts
    last_wins!(opts.last_wins, names, view.module)
    # given as a list or as a map, asked by the name of an act
    opts = %{opts | last_wins: Map.new(opts.last_wins)}

    acts =
      for name <- names, name not in opts.except, do: view.module.__ash_act__(to_string(name))

    # one more than the calls: for the one who looks at the locks
    tried =
      Copy.with(repo, opts.times + 1, opts.migrations, fn copy ->
        Copy.reset(copy)
        gate = Gate.open()

        try do
          ids = copy |> Copy.rows() |> Edits.ids()

          all =
            Map.merge(opts, %{
              copy: copy,
              assigns: assigns,
              seen: seen,
              ids: ids,
              before: Edits.rows(copy, ids),
              guarded: Edits.guarded(names, opts.pages || pages(), file(view.module))
            })

          for act <- acts do
            found = act(act, all)
            {act, found, edits(act, found, all)}
          end
        after
          Gate.close(gate)
        end
      end)

    {view.module, tried}
  end

  defp last_wins!(given, names, screen) do
    for {name, why} <- given do
      if name not in names do
        raise ArgumentError,
              "last_wins: names #{inspect(name)}, which is no act of #{inspect(screen)}" <>
                if(near = Mistake.near(name, names), do: ": #{near}", else: "")
      end

      if not is_binary(why) or String.trim(why) == "",
        do: raise(ArgumentError, "last_wins: gives no reason for #{inspect(name)}")
    end
  end

  defp file(screen), do: screen |> Gen.screen_name() |> Gen.dashed()

  # the folder with all that the pages are made of, `assets` of `assets/lib/screens`
  defp pages do
    out = Mix.Project.config()[:ash_live_vue][:out] || "assets"
    out |> Path.split() |> hd()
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

  ## two edits that differ

  # {what was tried, the lost ones}
  defp edits(act, [%{input: base} | _], all) do
    if Act.action(act).type in [:destroy, :read] do
      {[], []}
    else
      optional = for {key, false} <- keys(act, all), do: key

      one = if all.last_wins[act.name], do: [], else: for({key, _} <- keys(act, all), do: [key])

      # a document written whole shows itself by one input already, unless the last one may win there
      two =
        for {key, i} <- Enum.with_index(optional),
            {other, j} <- Enum.with_index(optional),
            j == i + 1 or (j > i and is_map_key(all.last_wins, act.name)),
            do: [key, other]

      found = for keys <- one ++ two, found = pair(act, base, keys, all), do: {keys, found}
      tried = for {keys, _} <- found, do: Enum.join(keys, " + ")
      {tried, for({_, %{} = lost} <- found, do: lost)}
    end
  end

  defp edits(_act, _why, _all), do: {[], []}

  # the inputs to change, with whether the action asks for them
  defp keys(act, all) do
    fields = if act.name in all.guarded, do: for(f <- Was.fields(act), do: f.name), else: []
    inputs = Act.inputs(act)
    rules = BothSides.Ash.form(act.resource, act.action, for(i <- inputs, do: i.name))

    if(Act.record?(act), do: [{"id", true}], else: []) ++
      for i <- inputs, i.name not in fields, rules[i.name].type != :boolean do
        {Act.camel(i.name), rules[i.name].required}
      end
  end

  # nil: there are no two such calls that get through alone and leave something else
  defp pair(act, base, keys, all) do
    others = fn key -> Map.drop(base, keys -- [key]) end

    found =
      case keys do
        [key] -> act |> calls(key, base, all) |> Enum.take(2)
        [key, other] -> for k <- [key, other], do: act |> calls(k, others.(k), all) |> Enum.at(0)
      end

    with [{one, first}, {two, second}] when first != second <- found,
         {:ok, again} <- left(act, one, all),
         {:ok, both} <- together(act, one, two, all) do
      case Edits.lost(all.before, %{first: first, again: again, second: second, both: both}) do
        nil -> :kept
        {who, where} -> %{inputs: [one, two], lost: who, where: where}
      end
    else
      :refused -> :kept
      _nothing_to_compare -> nil
    end
  end

  # {input, the rows it leaves} for other values of this key that do change something
  defp calls(act, key, base, all) do
    1..@tries
    |> Stream.map(fn i ->
      :rand.seed(:exsss, :erlang.phash2({act.name, key, i}, 4_294_967_296))
      (Step.input(act, all.seen, all) || %{})[key]
    end)
    |> Stream.reject(&is_nil/1)
    |> Stream.uniq()
    |> Stream.flat_map(fn value ->
      input = Map.put(base, key, value)

      case left(act, input, all) do
        {:ok, rows} when rows != all.before -> [{input, rows}]
        _ -> []
      end
    end)
  end

  defp left(act, input, %{copy: copy} = all) do
    call = fn -> call(act, input, all) end
    reply = call |> alone(all.timeout) |> ended!("one call of", act, input, all)
    rows = if ok?(reply), do: {:ok, Edits.rows(copy, all.ids)}, else: :error
    Copy.reset(copy)
    rows
  end

  defp together(act, one, two, %{copy: copy} = all) do
    calls = for input <- [one, two], do: fn -> call(act, input, all) end

    replies =
      copy |> Gate.run(calls, all.timeout) |> ended!("two calls at once of", act, one, all)

    rows = if Enum.all?(replies, &ok?/1), do: {:ok, Edits.rows(copy, all.ids)}, else: :refused
    Copy.reset(copy)
    rows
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

  defp summary(tried) do
    acts = for {act, found, _edits} <- tried, do: {act, found}
    races = for {act, [_ | _] = found} <- acts, race = Enum.find(found, &race?/1), do: {act, race}
    lost = for {act, _, {_, [lost | _]}} <- tried, do: {act, lost}

    if races != [] or lost != [] do
      said = [if(races != [], do: report(races)), if(lost != [], do: report_lost(lost))]
      raise ExUnit.AssertionError, message: said |> Enum.reject(&is_nil/1) |> Enum.join("\n")
    end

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

    edits = for {act, _, {[_ | _] = keys, _}} <- tried, into: %{}, do: {act.name, keys}
    %{calls: calls, edits: edits, untested: untested}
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

  defp report_lost(lost) do
    """
    of two different edits at once one is lost, and nobody is told:

    #{Enum.map_join(lost, "\n", &lost/1)}
    One of the two has to be refused, or both kept:

      * a form that edits a record: `useEdit(act.name, ...)` in the page, the second is refused
      * a part of a document that is written back whole: `change get_and_lock_for_update()` first
      * one value, and the last one is to win: say so and why, `last_wins: [name: "..."]`

    See "Two different edits" in AshLiveVue.AtOnce.
    """
  end

  defp lost({act, %{inputs: [one, two], lost: who, where: where}}) do
    """
      act #{inspect(act.name)} (#{action(act)}): both are told it is saved, and the #{who} is lost in #{where}
        #{show(one)}
        #{show(two)}
    """
  end

  defp action(act), do: "#{act.resource |> Module.split() |> List.last()}.#{act.action}"

  defp race({act, race}) do
    """
      act #{inspect(act.name)} (#{action(act)}) with #{show(race.input)}
        one after another: #{race.in_turn} of #{race.times} carried out, then #{inspect(race.refusal)}
        at once:           #{race.at_once} of #{race.times} carried out
    """
  end

  defp show(input), do: inspect(input, printable_limit: 120, limit: 20)
end
