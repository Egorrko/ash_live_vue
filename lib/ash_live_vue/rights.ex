defmodule AshLiveVue.Rights do
  @moduledoc ~S"""
  Who sees what and who may call which act, as a table in a committed file: access opened by
  accident is a changed line of the diff.

      test "who sees and does what", ctx do
        AshLiveVue.Rights.check!("test/rights.txt",
          people: [owner: ctx.owner, member: ctx.member, stranger: ctx.stranger, nobody: nil],
          records: [home: ctx.home, theirs: ctx.theirs, milk: ctx.milk],
          open: fn _screen, person, path -> live(log_in(person), path) end,
          paths: %{MyAppWeb.ListLive => ~p"/lists/#{ctx.home}"},
          acts: %{
            MyAppWeb.ListLive => [
              rename_list: %{id: ctx.home.id, title: "x"},
              delete_item: [open: %{id: ctx.milk.id}, bought: %{id: ctx.bought.id}]
            ]
          }
        )
      end

      test "every screen is in a table of rights" do
        AshLiveVue.Rights.every_screen!()
      end

  The file; `home` is a list of the owner that the member shares, `theirs` is the stranger's:

      MyAppWeb.ListLive
      owner    member   stranger  nobody
      yes      yes      no page   no page  open /lists/home
      no page  no page  yes       no page  open /lists/theirs
      no page  no page  sees      no page  list, theirs  {id, title}  at /lists/theirs
      sees     sees     no page   no page  items, milk  {id, title}
      sees     sees     no page   no page  list, home  {id, title}
      -        -        no page   no page  theirs  not on the page
      yes      no       unseen    no page  rename_list  List.rename(id, title)
      unseen   unseen   yes       no page  rename_list, id: theirs  List.rename(id, title)
      yes      yes      unseen    no page  delete_item, open  Item.destroy(id)
      no       no       unseen    no page  delete_item, bought  Item.destroy(id)

  `RIGHTS=update mix test <file>` writes it and prints what has changed. Read that before the
  commit: the test passes from then on, whatever the table says.

    * `:people` - name -> whatever `:open` takes for a person
    * `:records` - name -> a record of Ash that the test has made: an own one, a shared one, and of
      each resource one that is somebody else's. Without it the table has the acts alone
    * `:open` - (screen, person, path) -> what `live/2` gives; (screen, person) for a screen with no
      record in its address
    * `:paths` - screen -> its address, for an `:open` of three
    * `:acts` - screen -> an example of the input for each of its acts, with the keys of the page
      (`teamId`), `[]` for a screen without acts; the file of `files:` is a `Plug.Upload` under the
      name of its argument. Where the state of a record decides, several examples, each with a name.
      Where the input depends on the person, a function of the name in `:people`.

  ## What a person sees

  Looked at is what has reached the page, the props of its Vue components when the tasks of the screen
  are done, not what a policy would say: a read with `authorize?: false` or a forgotten filter is seen as
  well as an open policy. LiveVue has to tell the props after the first render:
  `config :live_vue, track_client_props: true` in `config/test.exs`.

  A line is a prop and a record in it, with the names of the fields that went out. `sees` or `-` is the
  cell. `list.owner` is the object under `owner`; one without an id belongs to the fields of the object around
  it, `{id, owner.email}`. People who are given different fields of a record have a line each. `unnamed` is
  any record that `records:` does not name; a line with no record is a prop that shows none.

  A record is found by its id, and where the page has no id, by a text of its own: four characters or
  more that no other of the `records:` has. So give them titles that differ.

  ## The ids of others

  With `records:` each person also tries what a page can be made to send: the ids of the other records in the
  place of the one in the address (`open /lists/theirs`, and what is seen there), and in the `id` and the
  `list_id` of each act, the rest of the input as in its first example (`rename_list, id: theirs`). A `yes`
  there, of one who has no right to it, is a hole. A person who is sent away from the address of
  `paths:` calls the acts that take an id from another page of the screen, their own.

  ## The acts

  Each act is really called, with the assigns of the screen as this person opened it, and taken back
  by a savepoint in the sandbox of Ecto (of `config :ash_live_vue, repo:`). `Ash.can?` would not do: it
  does not find the record, nor run what the action itself checks. The cells:

    * `yes` - carried out; the page has opened
    * `no` - refused as forbidden
    * `unseen` - the record is there, this person's read does not find it
    * `nothing` - `add:` gave nil, the screen has nothing to act on
    * `gone` - the action itself did not find something
    * `invalid` - with the id of another record: refused by a rule of the action, not by the rights
    * `no page` - the screen sent the person away, or answered 403 or 404
    * `raises` - the page of another record: the screen died instead of sending the person away

  The test fails, whatever is in the file, when

    * an act of a named screen has no example: a new act is not forgotten
    * an example is refused for another reason than the rights, as a wrong input
    * nobody gets through an act, or an example has none of the first three cells
    * a screen does not open because it raised
    * with `records:`, an address has an id and there is no other record to try in its place, or a
      `data` shows records and `records:` names none of them

  ## A right taken away from an open page

  The table opens each page anew. A page that was open before is the other half:

      test "who is taken off the list is out at once", ctx do
        AshLiveVue.Rights.taken_away!(
          open: fn _screen -> live(log_in(ctx.member), ~p"/lists/#{ctx.home}") end,
          take: fn -> Ash.destroy!(ctx.membership, authorize?: false) end,
          records: [home: ctx.home, milk: ctx.milk],
          acts: %{MyAppWeb.ListLive => [add_item: %{title: "x"}, delete_item: %{id: ctx.milk.id}]}
        )
      end

  See `taken_away!/1`.

  ## What it does not see

  A screen that is not named: that is for `every_screen!/1`. What a page shows beside the props of its
  components: text in HEEx, slots, answers of acts, what is pushed to it. What comes after a `state` is set
  (another page of rows, a filter), an entry of a `run` that is not there yet, an id of somebody else in a
  `state`. An id inside of an embedded input. A value of the input that is allowed to one and not to
  another, unless there is an example of it. Rules that are validations: they refuse as `invalid`, test them on
  the action. What an action does outside this database is not taken back. `once:` and `then:` are left
  out, and nothing is announced to other screens.

  ## A table from before `records:`

  Without `records:` the table is what it was, and its file stays as it is. With it the first line and
  the lines of `open`, of the props and of the other ids are new: `RIGHTS=update` once, and read them.
  """
  alias AshLiveVue.{Act, Checked, Deaths, Fuzz, Mistake, Upload}
  alias AshLiveVue.Fuzz.Records
  alias AshLiveVue.Rights.{Screens, Seen, Taken}

  @sent_away [:redirect, :live_redirect]

  @acts_alone "# Who may call which act (AshLiveVue.Rights), written by a test\n"

  @with_records """
  # Who sees what and may call which act (AshLiveVue.Rights), written by a test
  # sees: it was in the props of the page, with the {fields}; unnamed: a record the test has no name for
  # A name in an address, or after "id: ", is a record of the test whose id the person has sent
  """

  @doc "Compares the table with the file; with `RIGHTS=update` writes it."
  @spec check!(Path.t(), keyword()) :: :ok
  def check!(path, opts) do
    opts = Keyword.validate!(opts, [:people, :open, :acts, :records, paths: %{}])
    [people, open, examples] = for key <- [:people, :open, :acts], do: Keyword.fetch!(opts, key)
    given = %{people: people, open: open, paths: paths!(open, opts[:paths]), known: known!(opts)}

    {parts, problems} =
      examples
      |> Enum.sort_by(&inspect(elem(&1, 0)))
      |> Enum.map(fn {screen, examples} -> screen(screen, examples, given) end)
      |> Enum.unzip()

    text = Enum.join([if(given.known, do: @with_records, else: @acts_alone) | parts], "\n")

    case List.flatten(problems) do
      [] ->
        compare!(path, text)
        for {screen, _examples} <- examples, do: Checked.mark(:rights, screen)
        :ok

      problems ->
        flunk(problems(problems, diff(read(path), text, :all)))
    end
  end

  @doc """
  Fails when a screen of the application (a module with `use AshLiveVue`) is in no table of rights, and
  says what to write.

      AshLiveVue.Rights.every_screen!(except: [{MyAppWeb.AboutLive, "the same text for everybody"}])

    * `:except` - screens that need no table, each with the reason. One that is in a table after all,
      or is no longer there, fails too
    * `:files` ("test/**/*.txt") - where the tables are; they are known by their first line
    * `:app` - the application of this Mix project when not given
  """
  @spec every_screen!(keyword()) :: :ok
  def every_screen!(opts \\ []) do
    opts = Keyword.validate!(opts, [:app, except: [], files: "test/**/*.txt"])

    case Screens.problems(opts) do
      [] -> :ok
      problems -> flunk(Enum.join(problems, "\n\n"))
    end
  end

  @doc """
  Opens each screen of `:acts` as one person, takes a right from them while the page is open, and fails
  when

    * an act that they could call before is still carried out. It is called through the open page, so a
      hook of the screen counts as well as a policy
    * a record of `:records`, or a field of it, that a page opened anew does not give them, is still on
      the open page a moment after, or comes to it when it reads its data again
    * there was nothing to lose: nobody knows then whether the test tries what it should

    * `:open` - screen -> what `live/2` gives, as the person who has the right
    * `:take` - takes it away, by the action of the application: a screen hears of that one. Each screen
      starts from what the test has made, so it is called once for each
    * `:records` - as in `check!/2`: what they see by this right
    * `:acts` - as in `check!/2`. An act that the person could not call before says nothing and is passed by
    * `:still` - `%{screen => [act: "why they may go on with it"]}`

  What is mended where it is red: an act whose policy reads the actor's own field (a role) needs
  `actor: &fresh_user/1`, a loader the same; a resource that gives the right (the membership) belongs into
  `on:` of the data.

  What a page shows is known by `:records` alone, in the props of its Vue components. Not seen: an event of the
  screen's own, `state`, a `run`, answers of acts.
  """
  @spec taken_away!(keyword()) :: :ok
  def taken_away!(opts) do
    opts = Keyword.validate!(opts, [:open, :take, :records, :acts, still: %{}])
    for key <- [:open, :take, :records, :acts], do: Keyword.fetch!(opts, key)

    case Taken.problems(Map.put(Map.new(opts), :known, known!(opts))) do
      [] -> :ok
      problems -> flunk(Taken.said(problems))
    end
  end

  @doc false
  def known!(opts) do
    with records when records != nil <- opts[:records],
         {:error, text} <- Seen.known(records) do
      flunk(text)
    else
      {:ok, known} -> known
      nil -> nil
    end
  end

  defp paths!(open, paths) do
    if not is_function(open, 3) and Enum.any?(paths),
      do: flunk("paths: are given to an open: of three: fn _screen, person, path -> ... end")

    Map.new(paths)
  end

  ## one screen: its part of the table and what is wrong with the examples

  defp screen(screen, examples, given) do
    cond do
      not (Code.ensure_loaded?(screen) and function_exported?(screen, :__ash_screen__, 0)) ->
        {[], ["#{inspect(screen)} is not a screen: it has no `use AshLiveVue`"]}

      is_function(given.open, 3) and not is_map_key(given.paths, screen) ->
        {[],
         ["#{inspect(screen)} has no address: add it to paths:, #{inspect(screen)} => ~p\"/...\""]}

      true ->
        table(screen, examples, given)
    end
  end

  defp table(screen, examples, %{people: people, known: known} = given) do
    names = screen.__ash_screen__().acts
    path = given.paths[screen]
    pages = pages(given, screen, path)

    # the same screen with the records of others in its address
    others =
      for other <- if(path && known, do: Seen.others(path, known), else: []),
          do: {other, pages(given, screen, other)}

    acts =
      for name <- names, cases = cases(examples[name]), cases != [] do
        act = screen.__ash_act__(to_string(name))
        targets = targets(act, cases, Keyword.keys(people), known || [])
        pages = if targets == [] or act.opts[:add], do: pages, else: elsewhere(pages, others)
        rows = for {label, example} <- cases, do: {label, cells(act, example, nil, pages)}

        swapped =
          for {label, swap} <- swaps(targets, cases, Keyword.keys(people), known || []),
              do: {label, cells(act, elem(hd(cases), 1), swap, pages) |> only_rights()}

        {act, rows, swapped}
      end

    {seen, unseen} = if known, do: seen(screen, pages, others, given), else: {[], []}

    problems =
      for({who, {:raised, text}} <- pages, do: "#{who} cannot open #{inspect(screen)}: #{text}") ++
        unseen ++
        given(screen, names, examples) ++
        for {act, rows, _swapped} <- acts, problem <- proves(screen, act, rows), do: problem

    acts = for {act, rows, swapped} <- acts, do: {act, rows ++ swapped}
    {text(screen, Keyword.keys(people), seen, acts), problems}
  end

  defp pages(given, screen, path),
    do: for({who, person} <- given.people, do: {who, page(given, screen, person, path)})

  # An act that takes an id from the page takes it on any page of the screen: who is sent away from
  # this one calls it from their own.
  defp elsewhere(pages, others) do
    for {who, page} <- pages do
      own = for {_path, pages} <- others, {^who, {:ok, _} = page} <- pages, do: page
      {who, if(page == :sent_away, do: List.first(own, page), else: page)}
    end
  end

  defp cells(act, example, swap, pages),
    do: for({who, page} <- pages, do: {who, cell(act, example, swap, who, page)})

  ## what is seen: rows of the table and what they do not tell

  defp seen(screen, pages, others, %{known: known} = given) do
    path = given.paths[screen]
    found = found(pages, known)

    others =
      for {other, pages} <- others do
        at = Seen.named(other, known)
        found = found(pages, known)
        # a prop that shows no record is the same as above
        records =
          for {who, seen} <- found, do: {who, if(is_list(seen), do: records(seen), else: seen)}

        rows = for {cells, line} <- Seen.rows(records, known), do: {cells, line <> "  at #{at}"}
        [{opened(pages, "raises"), "open #{at}"} | rows]
      end

    rows =
      if(path, do: [{opened(pages, "?"), "open #{Seen.named(path, known)}"}], else: []) ++
        Enum.concat(others) ++ Seen.rows(found, known) ++ Seen.missing(found, known)

    {rows, not_told(screen, pages, found) ++ not_tried(screen, pages, given)}
  end

  defp records(seen), do: Enum.filter(seen, fn {_path, name, _} -> name not in [nil, :empty] end)

  defp opened(pages, raised) do
    for {_who, page} <- pages do
      case page do
        {:ok, _page} -> "yes"
        :sent_away -> "no page"
        {:raised, _text} -> raised
      end
    end
  end

  # who -> what is in the props, or the cell of one who has no page
  defp found(pages, known) do
    for {who, page} <- pages do
      case page do
        {:ok, %{props: props}} when is_list(props) -> {who, Seen.sightings(props, known)}
        :sent_away -> {who, "no page"}
        _raised_or_untracked -> {who, "?"}
      end
    end
  end

  defp not_told(screen, pages, found) do
    data = screen.__ash_screen__().data |> List.flatten() |> Enum.map(&to_string/1)
    props = for {_who, {:ok, %{props: props}}} <- pages, do: props

    cond do
      :untracked in props ->
        [
          "what #{inspect(screen)} gives to its page after the first render is not known: set " <>
            "config :live_vue, track_client_props: true in config/test.exs"
        ]

      data != [] and props != [] and Enum.all?(props, &(&1 == [])) ->
        [
          "#{inspect(screen)} has data and no Vue component on its page: what is seen there is not known"
        ]

      true ->
        for name <- data, Seen.only_unnamed?(found, name) do
          "data :#{name} of #{inspect(screen)} shows records, and records: names none of them, so nobody " <>
            "knows whose they are: add an own one and one of somebody else"
        end
    end
  end

  # an address with an id, in the place of which no other has been tried
  defp not_tried(screen, pages, %{known: known} = given) do
    path = given.paths[screen]

    params =
      Enum.find_value(pages, [], fn {_who, page} ->
        with {:ok, %{params: p}} <- page, do: Seen.ids(p), else: (_ -> nil)
      end)

    for {name, id} <- params, path == nil or not Seen.swapped?(path, id, known) do
      "the address of #{inspect(screen)} has the id of a record (#{name}), and nobody has tried the id of " <>
        cond do
          path == nil ->
            "another. Open it by its address:\n" <>
              "      open: fn _screen, person, path -> live(..., path) end,\n" <>
              "      paths: %{#{inspect(screen)} => ~p\"/...\"}"

          one = Enum.find(known, &(&1.param == id)) ->
            "another: add to records: a #{inspect(one.resource)} of somebody else, beside #{one.name}"

          true ->
            "another: add to records: this one and one of somebody else"
        end
    end
  end

  ## the ids of other records in an act

  # {label, {key of the page, value}}
  defp swaps(targets, cases, people, known) do
    for {key, resource, list?} <- targets,
        one <- known,
        one.resource == resource and one.id != nil,
        not Enum.any?(cases, fn {_label, example} ->
          Enum.all?(people, &(one.id in ids(example, &1, key)))
        end) do
      {"#{key}: #{one.name}", {key, if(list?, do: [one.id], else: one.id)}}
    end
  end

  # the inputs that take the id of a record: by their name, or by what the examples give
  defp targets(act, cases, people, known) do
    record = if Act.record?(act), do: [{"id", act.resource, false}], else: []

    record ++
      for input <- Act.inputs(act),
          key = Act.camel(input.name),
          resource = Records.resource(act, input.name) || of_example(key, cases, people, known),
          do: {key, resource, match?({:array, _}, input.type)}
  end

  defp of_example(key, cases, people, known) do
    ids = for {_label, example} <- cases, who <- people, id <- ids(example, who, key), do: id
    Enum.find_value(known, &(&1.id in ids && &1.resource))
  end

  defp ids(example, who, key) do
    for {name, value} <- example(example, who),
        to_string(name) == key,
        id <- List.wrap(value),
        is_binary(id) or is_integer(id),
        do: to_string(id)
  end

  @doc false
  def example(example, who), do: if(is_function(example), do: example.(who), else: example)

  # the first example is right for its own record: what else is wrong with another says nothing
  defp only_rights(cells),
    do: for({who, said} <- cells, do: {who, if(is_tuple(said), do: "invalid", else: said)})

  ## the examples

  # one example, or several with their names
  @doc false
  def cases([{_label, _example} | _] = cases), do: cases
  def cases(example) when is_map(example) or is_function(example, 1), do: [{nil, example}]
  def cases(_none), do: []

  @doc false
  def given(screen, names, examples) do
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

  @doc false
  def files(act), do: act.opts[:files] || []

  ## the screen as a person has it: its on_mount, its mount, its data

  # {:ok, %{assigns: _, params: _, props: _}}, :sent_away or {:raised, text}
  defp page(%{open: open, known: known}, screen, person, path) do
    open = if is_function(open, 3), do: &open.(&1, &2, path), else: open
    # a LiveView that dies takes the test with it, also a moment later: it is let go of. The
    # supervisor of the test stays: the first page would start it
    {:ok, _pid} = ExUnit.fetch_test_supervisor()
    trap = Process.flag(:trap_exit, true)
    linked = links()

    try do
      Deaths.watched(fn deaths -> open.(screen, person) |> assigns(deaths, known != nil) end)
    catch
      kind, reason -> died(kind, reason, __STACKTRACE__)
    after
      Enum.each(links() -- linked, &Process.unlink/1)
      forget_exits(Map.new(linked, &{&1, true}))
      Process.flag(:trap_exit, trap)
    end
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

  defp assigns({:ok, view, _html}, deaths, props?), do: asked(view, deaths, props?)
  defp assigns({:error, {kind, _to}}, _deaths, _props?) when kind in @sent_away, do: :sent_away

  defp assigns(other, _deaths, _props?),
    do: {:raised, "open: gave #{inspect(other, limit: 5)}, not what `live/2` gives"}

  defp asked(view, deaths, props?) do
    case Fuzz.settled(view, 5_000) do
      html when is_binary(html) ->
        assigns = :sys.get_state(view.pid).socket.assigns
        # an open page would read what an act has changed for a moment
        GenServer.stop(view.pid, :shutdown, 5_000)
        params = Deaths.params(deaths, view.pid)
        {:ok, %{assigns: assigns, params: params, props: if(props?, do: Seen.props(html))}}

      {:error, {kind, _to}} when kind in @sent_away ->
        :sent_away
    end
  catch
    :exit, reason ->
      # "no process" is all that is left to the one who asks too late
      why =
        case Deaths.of(deaths, view.pid) do
          {:ok, why} -> why
          :error -> reason
        end

      :erlang.raise(:exit, why, __STACKTRACE__)
  end

  @doc false
  # what a screen died of: `:sent_away`, or `{:raised, text}`
  def died(:exit, {:shutdown, {kind, _to}}, _stack) when kind in @sent_away, do: :sent_away
  # the exit of a call: what the other process died of, then the call
  def died(:exit, {reason, {_module, _fun, _args}}, stack), do: died(:exit, reason, stack)

  def died(:exit, {error, [_ | _] = stack}, _stack) when is_exception(error),
    do: died(:error, error, stack)

  def died(kind, reason, stack) do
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

  @doc false
  # a cell of the table, or {:wrong, why the example says nothing}
  def cell(_act, _example, _swap, _who, :sent_away), do: "no page"
  def cell(_act, _example, _swap, _who, {:raised, _text}), do: "?"

  def cell(act, example, swap, who, {:ok, %{assigns: assigns}}) do
    {files, input} = example |> example(who) |> Map.split(files(act))
    # as over the wire
    input = input |> Jason.encode!() |> Jason.decode!()
    input = if swap, do: Map.put(input, elem(swap, 0), elem(swap, 1)), else: input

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
  defp text(screen, people, seen, acts) do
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

    seen = for {cells, line} <- seen, do: row.(cells, line)
    Enum.join([inspect(screen), "\n", row.(Enum.map(people, &to_string/1), "") | seen ++ rows])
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
        IO.puts("#{path} is written, read what has changed:\n\n#{diff(old, text)}#{hint(text)}")

      true ->
        flunk("""
        the rights are not those of #{path}:

        #{grown(old, text)}#{diff(old, text)}
        Is each line what you wanted? Then RIGHTS=update mix test, and commit the file.
        """)
    end
  end

  # the lines are new because the table tells more, not because a right has changed
  defp grown(@acts_alone <> _, @with_records <> _),
    do: """
    With records: the table also tells what each person sees and what the ids of others do. These lines
    are new, those of the acts are as before unless they are marked too.

    """

  defp grown(_old, _new), do: ""

  defp hint(@acts_alone <> _),
    do: "\nWhat each person sees is not in it: give records: too (AshLiveVue.Rights)."

  defp hint(_text), do: ""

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

  @doc false
  def flunk(text), do: raise(ExUnit.AssertionError, message: text)
end
