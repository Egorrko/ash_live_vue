defmodule AshLiveVue.Rights do
  @moduledoc ~S"""
  Who may call which act, as a table in a committed file: access opened by accident is a changed
  line of the diff. For the few screens whose rights matter; the application names them.

      test "who may do what", ctx do
        AshLiveVue.Rights.check!("test/rights.txt",
          people: [owner: ctx.owner, member: ctx.member, stranger: ctx.stranger, nobody: nil],
          open: fn MyAppWeb.ListLive, person -> live(log_in(person), ~p"/lists/#{ctx.list}") end,
          acts: %{
            MyAppWeb.ListLive => [
              rename_list: %{id: ctx.list.id, title: "x"},
              delete_item: [open: %{id: ctx.item.id}, bought: %{id: ctx.bought.id}]
            ]
          }
        )
      end

  The file:

      MyAppWeb.ListLive
      owner    member   stranger  nobody
      yes      no       unseen    no page  rename_list  List.rename(id, title)
      yes      yes      unseen    no page  delete_item, open  Item.destroy(id)
      no       no       unseen    no page  delete_item, bought  Item.destroy(id)

  `RIGHTS=update mix test <file>` writes it and prints what has changed. Read that before the
  commit: the test passes from then on, whatever the table says.

    * `:people` - name -> whatever `:open` takes for a person
    * `:open` - (screen, person) -> what `live/2` gives
    * `:acts` - screen -> an example of the input for each of its acts, with the keys of the page
      (`teamId`); the file of `files:` is a `Plug.Upload` under the name of its argument. Where the
      state of a record decides, several examples, each with a name. Where the input depends on the
      person, a function of the name in `:people`.

  Each act is really called, with the assigns of the screen as this person opened it, and taken back
  by a savepoint in the sandbox of Ecto (of `config :ash_live_vue, repo:`). `Ash.can?` would not do: it
  does not find the record, nor run what the action itself checks. The cells:

    * `yes` - carried out
    * `no` - refused as forbidden
    * `unseen` - the record is there, this person's read does not find it
    * `nothing` - `add:` gave nil, the screen has nothing to act on
    * `gone` - the action itself did not find something
    * `no page` - the screen sent the person away, or answered 403 or 404

  The last three say nothing of the rights. The test fails, whatever is in the file, when

    * an act of a named screen has no example: a new act is not forgotten
    * an example is refused for another reason than the rights, as a wrong input
    * nobody gets through an act, or an example has none of the first three cells
    * a screen does not open because it raised

  ## What it does not see

  A screen that is not named. What a page shows: the rights to read. A value of the input that is
  allowed to one and not to another, unless there is an example of it. Rules that are validations: they
  refuse as `invalid`, test them on the action. What an action does outside this database is not taken
  back. `once:` and `then:` are left out, and nothing is announced to other screens.
  """
  alias AshLiveVue.{Act, Mistake, Upload}

  @sent_away [:redirect, :live_redirect]

  @doc "Compares the table with the file; with `RIGHTS=update` writes it."
  @spec check!(Path.t(), keyword()) :: :ok
  def check!(path, opts) do
    opts = Keyword.validate!(opts, [:people, :open, :acts])
    [people, open, examples] = for key <- [:people, :open, :acts], do: Keyword.fetch!(opts, key)

    {parts, problems} =
      examples
      |> Enum.sort_by(&inspect(elem(&1, 0)))
      |> Enum.map(fn {screen, examples} -> screen(screen, examples, people, open) end)
      |> Enum.unzip()

    text =
      Enum.join(
        ["# Who may call which act (AshLiveVue.Rights), written by a test\n" | parts],
        "\n"
      )

    case List.flatten(problems) do
      [] -> compare!(path, text)
      problems -> flunk(problems(problems, diff(read(path), text, :all)))
    end
  end

  ## one screen: its part of the table and what is wrong with the examples

  defp screen(screen, examples, people, open) do
    if Code.ensure_loaded?(screen) and function_exported?(screen, :__ash_screen__, 0),
      do: table(screen, examples, people, open),
      else: {[], ["#{inspect(screen)} is not a screen: it has no `use AshLiveVue`"]}
  end

  defp table(screen, examples, people, open) do
    names = screen.__ash_screen__().acts
    pages = for {who, person} <- people, do: {who, page(open, screen, person)}

    acts =
      for name <- names, cases = cases(examples[name]), cases != [] do
        act = screen.__ash_act__(to_string(name))

        {act,
         for {label, example} <- cases do
           {label, for({who, page} <- pages, do: {who, cell(act, example, who, page)})}
         end}
      end

    problems =
      for({who, {:raised, text}} <- pages, do: "#{who} cannot open #{inspect(screen)}: #{text}") ++
        given(screen, names, examples) ++
        for {act, rows} <- acts, problem <- proves(screen, act, rows), do: problem

    {text(screen, Keyword.keys(people), acts), problems}
  end

  # one example, or several with their names
  defp cases([{_label, _example} | _] = cases), do: cases
  defp cases(example) when is_map(example) or is_function(example, 1), do: [{nil, example}]
  defp cases(_none), do: []

  defp given(screen, names, examples) do
    given = Keyword.keys(examples)

    for(name <- names, cases(examples[name]) == [], do: no_example(screen, name)) ++
      for(
        name <- Enum.uniq(given) -- names,
        do:
          "#{inspect(screen)} has no act #{inspect(name)}: take its example away" <>
            if(near = Mistake.near(name, names), do: ", or #{near}", else: "")
      ) ++
      for name <- Enum.uniq(given -- Enum.uniq(given)) do
        "act #{inspect(name)} of #{inspect(screen)} is given twice, and only the first would be " <>
          "tried. Several examples have names: #{name}: [one: %{...}, other: %{...}]"
      end
  end

  defp no_example(screen, name) do
    act = screen.__ash_act__(to_string(name))

    "act #{inspect(name)} of #{inspect(screen)} (#{Mistake.place(act.at)}) has no example, so " <>
      "nobody knows who may call it. Add to acts:, under #{inspect(screen)}:\n" <>
      "      #{name}: %{#{act |> keys() |> Enum.map_join(", ", &"#{&1}: ...")}}"
  end

  # what an example of the act may have
  defp keys(act) do
    if(Act.record?(act), do: ["id"], else: []) ++
      Enum.map(Act.inputs(act), &Act.camel(&1.name)) ++ Enum.map(files(act), &to_string/1)
  end

  defp files(act), do: act.opts[:files] || []

  ## the screen as a person has it: its on_mount, its mount, its data

  # {:ok, assigns}, :sent_away or {:raised, text}
  defp page(open, screen, person, left \\ 5) do
    # a LiveView that dies takes the test with it, also a moment later: it is let go of. The
    # supervisor of the test stays: the first page would start it
    {:ok, _pid} = ExUnit.fetch_test_supervisor()
    trap = Process.flag(:trap_exit, true)
    linked = links()

    result =
      try do
        open.(screen, person) |> assigns()
      catch
        :throw, :too_late when left > 0 -> :too_late
        kind, reason -> died(kind, reason, __STACKTRACE__)
      after
        Enum.each(links() -- linked, &Process.unlink/1)
        forget_exits(Map.new(linked, &{&1, true}))
        Process.flag(:trap_exit, trap)
      end

    if result == :too_late, do: page(open, screen, person, left - 1), else: result
  end

  defp links do
    {:links, links} = Process.info(self(), :links)
    Enum.filter(links, &is_pid/1)
  end

  defp forget_exits(linked) do
    receive do
      {:EXIT, pid, _reason} when not is_map_key(linked, pid) -> forget_exits(linked)
    after
      0 -> :ok
    end
  end

  defp assigns({:ok, view, _html}) do
    {:ok, asked(view)}
  end

  defp assigns({:error, {kind, _to}}) when kind in @sent_away, do: :sent_away

  defp assigns(other),
    do: {:raised, "open: gave #{inspect(other, limit: 5)}, not what `live/2` gives"}

  # A screen that dies just before it is asked leaves "no process" to the one who asks: what it died
  # of comes to those who watch it.
  defp asked(view) do
    ref = Process.monitor(view.pid)
    Phoenix.LiveViewTest.render_async(view, 5_000)
    assigns = :sys.get_state(view.pid).socket.assigns
    # an open page would read what an act has changed for a moment
    GenServer.stop(view.pid, :shutdown, 5_000)
    Process.demonitor(ref, [:flush])
    assigns
  catch
    :exit, reason ->
      receive do
        # it was dead before it was watched: another one is opened for the reason
        {:DOWN, _ref, :process, pid, :noproc} when pid == view.pid ->
          throw(:too_late)

        {:DOWN, _ref, :process, pid, why} when pid == view.pid ->
          :erlang.raise(:exit, why, __STACKTRACE__)
      after
        1_000 -> :erlang.raise(:exit, reason, __STACKTRACE__)
      end
  end

  defp died(:exit, {:shutdown, {kind, _to}}, _stack) when kind in @sent_away, do: :sent_away
  # the exit of a call: what the other process died of, then the call
  defp died(:exit, {reason, {_module, _fun, _args}}, stack), do: died(:exit, reason, stack)

  defp died(:exit, {error, [_ | _] = stack}, _stack) when is_exception(error),
    do: died(:error, error, stack)

  defp died(kind, reason, stack) do
    error = if kind == :error, do: Exception.normalize(:error, reason, stack), else: reason

    # an error that Phoenix answers with one of these is a page that sends away
    if is_exception(error) and Plug.Exception.status(error) in [401, 403, 404] do
      :sent_away
    else
      # as many calls as lead to the line of the application
      {:raised,
       Exception.format_banner(kind, error, stack) <>
         "\n" <> (stack |> Enum.take(6) |> Exception.format_stacktrace())}
    end
  end

  ## one call

  # a cell of the table, or {:wrong, why the example says nothing}
  defp cell(_act, _example, _who, :sent_away), do: "no page"
  defp cell(_act, _example, _who, {:raised, _text}), do: "?"

  defp cell(act, example, who, {:ok, assigns}) do
    example = if is_function(example), do: example.(who), else: example
    {files, input} = Map.split(example, files(act))
    # as over the wire
    input = input |> Jason.encode!() |> Jason.decode!()

    case called(Upload.give(act, files), input, assigns) do
      %{ok: true} -> "yes"
      %{code: "forbidden"} -> "no"
      %{code: "gone"} -> gone(act, input, assigns)
      %{code: "no_act"} -> {:wrong, "the page may send only #{Enum.join(keys(act), ", ")}"}
      %{code: code, error: text} -> {:wrong, "refused as #{inspect(code)}: #{text}"}
    end
  end

  defp gone(act, input, assigns) do
    found? = &match?({:ok, %{}}, Act.find(act, input["id"], &1))

    cond do
      (add = act.opts[:add]) && add.(assigns) == nil -> "nothing"
      not Act.record?(act) -> "gone"
      not found?.(authorize?: false) -> {:wrong, "there is no record with this id"}
      found?.(actor: Act.actor(act, assigns)) -> "gone"
      true -> "unseen"
    end
  end

  # A savepoint and no transaction: that one would keep the connection to this process, and an
  # action that waits for a task with queries of its own would wait for ever. The sandbox wraps a
  # query into a savepoint, which would end ours with it, unless it is told not to.
  defp called(act, input, assigns) do
    savepoint!("SAVEPOINT ash_live_vue_rights")
    # as inside `Ash.transact`: what is to be announced waits, and is dropped
    Process.put(:ash_started_transaction?, true)

    try do
      Act.run(act, input, assigns)
    after
      Process.delete(:ash_started_transaction?)
      Process.delete(:ash_notifications)
      savepoint!("ROLLBACK TO SAVEPOINT ash_live_vue_rights")
      savepoint!("RELEASE SAVEPOINT ash_live_vue_rights")
    end
  end

  defp savepoint!(sql) do
    repo =
      AshLiveVue.config(:repo) ||
        flunk(
          "the acts are taken back in the database: set `config :ash_live_vue, repo: MyApp.Repo`"
        )

    with {:error, error} <- repo.query(sql, [], sandbox_subtransaction: false) do
      flunk(
        "the acts are called for real and taken back, which needs a connection of " <>
          "Ecto.Adapters.SQL.Sandbox in this test: #{Exception.message(error)}"
      )
    end
  end

  ## what the examples of one act prove

  defp proves(screen, act, rows) do
    said = for {_label, cells} <- rows, {_who, said} <- cells, do: said

    cond do
      Enum.any?(said, &is_tuple/1) ->
        for {label, cells} <- rows, Enum.any?(cells, &is_tuple(elem(&1, 1))) do
          "the example of #{named(screen, act, label)} says nothing of the rights. " <>
            Enum.join(for({who, {:wrong, why}} <- cells, do: "#{who}: #{why}"), "; ") <>
            past_the_policy(for {who, "yes"} <- cells, do: who)
        end

      # the screen that raised is told already
      "?" in said ->
        []

      "yes" not in said ->
        [
          "nobody gets through #{named(screen, act, nil)}: either its policy refuses all, or the " <>
            "example is wrong, or the one who may is not in people:\n" <>
            Enum.map_join(rows, "\n", fn {label, cells} ->
              "      " <>
                if(label, do: "#{label} - ", else: "") <>
                Enum.map_join(cells, ", ", fn {who, said} -> "#{who}: #{said}" end)
            end)
        ]

      true ->
        for {label, cells} <- rows,
            not Enum.any?(cells, fn {_who, said} -> said in ["yes", "no", "unseen"] end) do
          "the example of #{named(screen, act, label)} says nothing of the rights: nobody gets " <>
            "as far as the record or the policy"
        end
    end
  end

  defp past_the_policy([]), do: ""

  # an access opened by accident often ends so: the action was not written for this person
  defp past_the_policy(through) do
    "\n      It is right for #{Enum.join(through, ", ")}: does the policy let the others in, and " <>
      "the action fail after that?"
  end

  defp named(screen, act, nil), do: "act #{inspect(act.name)} of #{inspect(screen)}"
  defp named(screen, act, label), do: named(screen, act, nil) <> " (#{label})"

  ## the text

  # the cells first: a longer name of an act then moves no other line of the diff
  defp text(screen, people, acts) do
    row = fn cells, end_of_line ->
      cells =
        for {who, cell} <- Enum.zip(people, cells),
            do: String.pad_trailing(cell, max(String.length("#{who}"), 7) + 2)

      String.trim_trailing(Enum.join(cells) <> end_of_line) <> "\n"
    end

    rows =
      for {act, rows} <- acts, {label, cells} <- rows do
        cells = for {_who, said} <- cells, do: if(is_binary(said), do: said, else: "?")
        row.(cells, "#{act.name}#{if label, do: ", #{label}"}  #{action(act)}")
      end

    Enum.join([inspect(screen), "\n", row.(Enum.map(people, &to_string/1), "") | rows])
  end

  # with its inputs: one more that a page may send is a line of the diff too
  defp action(act) do
    inputs = if(Act.record?(act), do: [:id], else: []) ++ Enum.map(Act.inputs(act), & &1.name)

    notes =
      for key <- [:actor, :add, :read], value = act.opts[key] do
        if is_function(value), do: " #{key}:", else: " #{key}: #{value}"
      end

    "#{act.resource |> Module.split() |> List.last()}.#{act.action}(#{Enum.join(inputs, ", ")})#{notes}"
  end

  defp problems(problems, table) do
    """
    the table of rights is not complete:

    #{Enum.map_join(problems, "\n\n", &"  * #{String.trim_trailing(&1)}")}

    What could be told (? - could not), against the file:

    #{table}
    """
  end

  ## the file

  defp compare!(path, text) do
    old = read(path)

    cond do
      old == text ->
        :ok

      System.get_env("RIGHTS") == "update" ->
        File.mkdir_p!(Path.dirname(path))
        File.write!(path, text)
        IO.puts("#{path} is written, read what has changed:\n\n#{diff(old, text)}")

      true ->
        flunk("""
        the rights are not those of #{path}:

        #{diff(old, text)}
        Is each line what you wanted? Then RIGHTS=update mix test, and commit the file.
        """)
    end
  end

  defp read(path), do: if(File.exists?(path), do: File.read!(path), else: "")

  # the changed lines under their screen and the names of the people, or all lines
  defp diff(old, text, show \\ :changed) do
    [old, new] = for text <- [old, text], do: text |> String.split("\n\n") |> Enum.map(&lines/1)
    [was, is] = for parts <- [old, new], do: Map.new(parts, &{hd(&1), &1})

    for title <- Enum.uniq(Enum.map(new ++ old, &hd/1)),
        show == :all or was[title] != is[title] do
      changed =
        for {kind, lines} <- List.myers_difference(was[title] || [], is[title] || []),
            line <- lines,
            kind != :eq or show == :all or line in Enum.take(is[title], 2),
            do: [%{eq: "  ", del: "- ", ins: "+ "}[kind], line, "\n"]

      changed
    end
    |> Enum.intersperse("\n")
  end

  defp lines(part),
    do: String.split(part, "\n", trim: true) |> then(&if(&1 == [], do: [""], else: &1))

  defp flunk(text), do: raise(ExUnit.AssertionError, message: text)
end
