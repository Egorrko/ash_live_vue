defmodule AshLiveVue do
  @moduledoc """
  A LiveView whose Vue screen reads data and calls Ash actions, with no `handle_event`.

      use AshLiveVue

      data :teams, &teams/1, on: [Team, TeamMember]

      act :create_team, Team, :create
      act :set_lead, TeamMember, :set_lead, instant: true, once: true

  `mix compile` writes a typed client for the screen; in Vue:

      const { data, act, error } = useScreen(teamsLive, props)
      await act.set_lead({ id, lead: true })

  ## data

  `data name, loader, opts`: the loader gets the assigns and returns the value (or `{:ok, value}`,
  `{:error, error}`), which becomes the assign `name`. A list of names takes a map with those keys.

    * `:on` - what makes it stale: resources (with `AshLiveVue.Notifier` among their notifiers),
      `{Resource, user_id: &(&1.current_user.id)}` for the records of one owner (its own id or that of
      a `belongs_to`; when a record goes to another, both hear it), and names of assigns.
      A change made by anybody, on any node, reads the value again.
      Many changes in a row take few readings, and the last change is always seen: the longer a
      reading takes, the longer the pause after it.
    * `:async` - read it in a task; `:failed` (assigns, reason -> value) is shown when the task died;
      without it the log gets the reason, the person general words. `:loading` (assigns -> value) is
      shown until the first value comes, and again when an assign of `:on` has changed: the reading on
      its way is stopped then, its query is cancelled. A change of records leaves the old value until
      the new one is there; one that comes during a reading is read after it.

  `load/1` and `refresh/2` also work in a task that loads the screen and gives its assigns back
  (`start_async`). The `:async` data and the runs start in the LiveView when that task is done, and
  what changed meanwhile is read again then.

  An open screen whose database is away, or does not keep up, shows what it showed and reads again
  by itself, after pauses that grow to 10 seconds; the reason is in the log once a minute, not once
  for each screen. An act that was carried out has succeeded all the same. A refusal is no such
  failure, nor is a mistake in the code: the screen fails and is opened again, so what a person may
  no longer read does not stay. The first opening has nothing to show: it fails.

  ## act

  `act name, Resource, :action, opts`. An update or a destroy finds its record by `id`, under the
  person's own rights. The resource must have an authorizer: without one anybody may call it.
  A record that went between the click and the change is refused as `gone`; one that is there and to
  which the condition of the action no longer applies (`optimistic_lock`), as `conflict`. A text with
  a null byte, an integer of more than 64 bits and an `id` that is none are refused beside their field.

    * `:refused` - the words for a refusal by a policy; read at each call, so `t("...")` fits;
      `use AshLiveVue, refused: t("...")` for every act that has none
    * `:add` - assigns -> inputs that the server fills in; the page neither sees nor sends them;
      nil: the screen has nothing to act on, the act is refused as `gone`
    * `:hide` - names of inputs that the page neither sees nor sends, though the action takes them:
      what `:add` fills in, or what this screen does not offer
    * `:actor` - assigns -> who calls it, when that is not `@current_user`: a person known by an
      e-mail and not signed in yet
    * `:read` - the read action that finds the record, when the primary one does not see it
      (an archived one)
    * `:show` - (result, assigns) -> the answer for the page, when the result itself is not one
      (after the commit: a check that may refuse belongs in the action);
      `{:error, error}` refuses; of a destroy, the result is the record that is gone
    * `:returns` - the type of the answer: `{type, constraints}` of Ash (`allow_nil?: true` among them
      when there may be none), or `{:ts, "Row[]", "@/lib/rows"}`
    * `:then` - (answer, socket) -> socket, for a navigation; not with `:once`. With a third
      argument it also gets what the action returned, which the page does not: the id of a run to
      follow (`AshLiveVue.Run.start/3`)
    * `:files` - names of uploads: the picked files go into the arguments of these names
    * `:instant` - the page shows an update or a destroy at once and takes it back on a refusal
    * `:once` - the page repeats the call until it is answered, and it is carried out once;
      not for an action with an `after_transaction` hook (`AshLiveVue.Once`)
    * `:async` - runs in a task: the screen stays alive, the page may cancel; not with `:once`
      or `:then`

  ### A form for a new record

      const form = useNew(act.create_team, () => ({ name: "" }))
      // v-model="form.draft.name", await form.save()

  After a success a field goes back to what the function gives, unless it was changed after it was
  sent; after a refusal everything stays. The same sent again before the answer is one record. A
  create almost always has `:once`: without it a call is refused at once when there is no connection.

  ### A form that edits a record

      const form = useEdit(act.rename_team, () => data.teams.find(t => t.id === openId.value))
      // v-model="form.draft.name", form.clash.name?.theirs, form.keep("name"), await form.save()

  Others may be editing it too. The form sends the changed fields with what they were, and the
  update is carried out only if the database still holds that (a condition of the `UPDATE`);
  otherwise it is refused as `conflict` with the field (`AshLiveVue.Conflict`). It works for every
  update act with no option. Not compared: arguments, maps, an action with `manual`, a data layer
  that takes no condition (Ets). A call without `was` is carried out as it comes.

  ## state

  `state name, default, opts`: a value the page sets (`set({ offset: 200 })`); data that names it in
  its `:on` is read again when it changes. A value of another kind than the default (a text for a
  number) is refused; `:check` (value -> boolean) decides instead. What no database keeps is refused
  before either, as in an act. `:type` - its TypeScript,
  `{:ts, "Sort", "@/lib/sort"}`; the value then comes as it is, unless there is a `:check`.

  ## run

  `run name, start, opts`: long queries whose results come later. `start` gets the assigns and the
  keys asked for (`:all` or a list) and returns `[{key, {:ok, id} | {:done, value} | {:error, error}
  | nil, info}]`. The assign `name` is a map: key -> `%{status, value, error, info}`, the status one
  of `"running" "queued" "succeeded" "failed" "cancelled" "none"`. The screen subscribes, follows
  and releases by itself.

    * `:on` - as for `data`: starts them again; `rerun(socket, name, keys)` starts some of them
    * `:value` - result -> what the entry keeps of it
    * `:show` - entries -> the value of the assign, when it is not the map itself
    * `:keep` - the old value stays on screen while another query takes its place
    * `:part` - (value, part) -> value, for an answer that comes in parts, as the text of an AI
    * `:stop` - `true`: the page may stop it, `stop("name", key)` of `useScreen`
    * `:ask` - (socket, keys, options) -> socket: the page may start entries,
      `ask("name", keys, options)`; `:ask_type` - the TypeScript of the options,
      `:refused` - as of an act
    * `:runner` - see `AshLiveVue.Run`, also for entries of the application's own (`:ids`, `:next`)

  ## upload

  `upload name, opts`: a file the person picks, sent at once with its progress; `opts` as of
  `allow_upload/3`. An act takes it with `files: [name]`. See `AshLiveVue.Upload`.

  ## Beside them

  `handle_event`, `handle_info` and `handle_async` of the screen work as without the library.
  An event named as an act does not reach `handle_event`: a page opened before the deploy that
  made it an act gets a refusal.
  A kind of declaration of the application's own: `AshLiveVue.Kind`.
  What the page is promised against what it gets, in tests: `AshLiveVue.Contract`.
  Who sees what and may call which act, as a table in a committed file: `AshLiveVue.Rights`.
  A test that presses everything on the screen: `AshLiveVue.Fuzz`.
  What two people pressing at once carry out twice: `AshLiveVue.AtOnce`.

  ## mistakes

  `mix compile` checks what the screen declares and says every mistake at once: the line, the word,
  what the action takes, what to write instead (`AshLiveVue.Mistake`). What it refuses would be a
  silent failure on the screen: a resource nobody hears, an input nobody gives, an answer that does
  not reach the page. A call that the screen cannot take is a warning in the log; the check that made
  a policy refuse an act is in the log of the level `debug`.

  ## config

      config :ash_live_vue,
        pubsub: MyApp.PubSub,
        repo: MyApp.Repo,                        # for once
        error: {MyAppWeb.ErrorText, :from},      # (error, refused) -> text | {text, field}
        read_failed: {MyAppWeb.Load, :failed},   # (socket, error) -> socket
        reads: 5,                                # screens of a node that read again at once
        runner: MyApp.Runs,                      # for run
        carry: {MyApp.Scope, :carry}             # wraps the function of a task

  All but `pubsub` may be left out. Without `error` the page gets short English texts: of a check
  that failed, its message; of a failure, only that there was one. An action refuses in words with
  `AshLiveVue.Refusal`. An error about one input of the page names it: `field` of the refusal; for an
  error of its own the application gives `{text, field}`.

  `read_failed` is called when data cannot be read, once for an outage; an open screen reads again
  after it all the same. A refusal comes to it too, and then the old value is its to take away.
  Without it a failed first `async` read is a flash, any other raises.

  `reads`: when a change reaches many screens, so many of a node read at once, half of the `pool_size`
  of `repo` unless it is given (5 without a `repo`). The rest of the pool is for the acts of people and
  for screens that are being opened: these never wait for a turn.
  """
  import Phoenix.Component, only: [assign: 3]
  import Phoenix.LiveView

  require Logger

  alias AshLiveVue.{Act, Contract, Mistake, NoAct, Notifier, Outage, Slots, Upload, Value}

  @flush_ms 50
  # after a reading of others' changes the next one waits so many times as long as it took
  @rest 3
  # a slot for reading that nobody gave back is free again after that
  @slot_ms 60_000

  defmacro __using__(opts) do
    quote do
      import AshLiveVue,
        only: [
          data: 2,
          data: 3,
          act: 3,
          act: 4,
          state: 2,
          state: 3,
          run: 2,
          run: 3,
          upload: 1,
          upload: 2,
          part: 3
        ]

      Module.register_attribute(__MODULE__, :ash_parts, accumulate: true)
      Module.register_attribute(__MODULE__, :ash_data, accumulate: true)
      Module.register_attribute(__MODULE__, :ash_acts, accumulate: true)
      Module.register_attribute(__MODULE__, :ash_state, accumulate: true)
      Module.register_attribute(__MODULE__, :ash_at, accumulate: true)
      @ash_screen unquote(Keyword.delete(opts, :refused))
      # read at each call: the words are in the language of the person
      def __ash_refused__, do: unquote(opts[:refused])
      @before_compile AshLiveVue
      on_mount({AshLiveVue, __MODULE__})
    end
  end

  defmacro data(names, loader, opts \\ []) do
    quote do
      @ash_at {{:data, unquote(names)}, unquote(at(__CALLER__))}
      @ash_data unquote(names)
      def __ash_data__(unquote(names)), do: {unquote(loader), unquote(opts)}
    end
  end

  defmacro act(name, resource, action, opts \\ []) do
    quote do
      @ash_at {{:act, unquote(name)}, unquote(at(__CALLER__))}
      @ash_acts unquote(name)
      def __ash_act__(unquote(to_string(name))),
        do: %Act{
          name: unquote(name),
          resource: unquote(resource),
          action: unquote(action),
          at: unquote(at(__CALLER__)),
          opts: Keyword.put_new(unquote(opts), :refused, __ash_refused__())
        }
    end
  end

  defmacro state(name, default, opts \\ []) do
    quote do
      @ash_at {{:state, unquote(name)}, unquote(at(__CALLER__))}
      @ash_state unquote(name)
      def __ash_state__(unquote(name)), do: {unquote(default), unquote(opts)}
    end
  end

  @doc "Declares long queries (`AshLiveVue.Run`)."
  defmacro run(name, start_or_opts, opts \\ [])

  defmacro run(name, opts, []) when is_list(opts) do
    quote do: part(AshLiveVue.Run, unquote(name), unquote(opts))
  end

  defmacro run(name, start, opts) do
    quote do: part(AshLiveVue.Run, unquote(name), [start: unquote(start)] ++ unquote(opts))
  end

  @doc "Declares a file the person picks (`AshLiveVue.Upload`)."
  defmacro upload(name, opts \\ []) do
    quote do: part(AshLiveVue.Upload, unquote(name), unquote(opts))
  end

  @doc "Declares a part of a kind (`AshLiveVue.Kind`)."
  defmacro part(kind, name, opts) do
    quote do
      @ash_at {{:part, unquote(name)}, unquote(at(__CALLER__))}
      @ash_parts {unquote(kind), unquote(name)}
      def __ash_part__(unquote(name)), do: unquote(opts)
    end
  end

  defmacro __before_compile__(env) do
    placed = env.module |> Module.get_attribute(:ash_at) |> Enum.reverse()
    once!(placed)

    quote do
      def __ash_at__(kind, name),
        do: List.keyfind(@ash_at, {kind, name}, 0, {nil, nil}) |> elem(1)

      def __ash_act__(_), do: nil

      def __ash_screen__,
        do: %{
          name: @ash_screen[:name] || AshLiveVue.Gen.screen_name(__MODULE__),
          data: Enum.reverse(@ash_data),
          acts: Enum.reverse(@ash_acts),
          state: Enum.reverse(@ash_state),
          parts: Enum.reverse(@ash_parts)
        }
    end
  end

  # where a declaration stands, for `AshLiveVue.Mistake`; a macro that declares it: its call
  defp at(caller), do: {Path.relative_to_cwd(caller.file), caller.line}

  defp once!(placed) do
    for {{kind, name}, [first, second | _]} <-
          Enum.group_by(placed, &elem(&1, 0), &elem(&1, 1)) do
      {file, line} = second

      mistake =
        Mistake.new(second, "#{kind} #{inspect(name)} is declared twice",
          word: if(is_atom(name), do: name),
          note: "first at #{Mistake.place(first)}",
          help: "rename one of them"
        )

      raise CompileError, file: file, line: line, description: Mistake.show(mistake)
    end
  end

  @doc false
  def on_mount(screen, _params, _session, socket) do
    %{data: data, state: state, parts: parts} = screen.__ash_screen__()
    socket = Enum.reduce(state, socket, &assign(&2, &1, elem(screen.__ash_state__(&1), 0)))

    if connected?(socket) do
      for name <- data ++ Keyword.values(parts),
          source <- on(screen, name),
          resource = resource(source),
          uniq: true do
        Notifier.subscribe(resource)
      end
    end

    socket =
      put_private(socket, :ash_live_vue, %{
        screen: screen,
        pid: self(),
        # names to read again; how many tasks are loading the screen (`read_in_task/2`)
        stale: MapSet.new(),
        tasks: 0,
        # names that were read once: a failure leaves them as they are
        read: MapSet.new(),
        # name -> {not to be read again before, failures in a row}
        due: %{},
        # {reference, when} of the next `:flush`
        timer: nil,
        # since when it waits for a slot
        since: nil,
        # async names that a task reads now -> its slot, and whether to read once more after it;
        # and what they showed before `:loading`
        busy: %{},
        before: %{},
        kept: %{}
      })

    socket =
      Enum.reduce(parts, socket, fn {kind, name}, socket ->
        kind.init(name, screen.__ash_part__(name), socket)
      end)

    {:cont,
     socket
     |> attach_hook(:ash_live_vue, :handle_event, &handle_event/3)
     |> attach_hook(:ash_live_vue, :handle_info, &handle_info/2)
     |> attach_hook(:ash_live_vue, :handle_async, &handle_async/3)}
  end

  @doc "Reads all data of the screen (in `mount`, or in the task that loads the screen)."
  def load(socket), do: read(socket, names(socket), names(socket))

  @doc "Reads the data and starts the runs that name one of the `sources` (resources, assigns) in `:on`."
  def refresh(socket, sources) do
    sources = List.wrap(sources)
    names = for n <- names(socket), stale?(socket, n, sources), do: n
    read(socket, names, Enum.filter(names, &asked_otherwise?(socket, &1, sources)))
  end

  # an assign has changed, not the records: what is on the screen answers another question
  defp asked_otherwise?(socket, name, sources),
    do: Enum.any?(on(screen(socket), name), &(resource(&1) == nil and &1 in sources))

  @doc """
  Tells the open screens, on every node, of a change that Ash did not see: SQL, a cascade, `Ash.bulk_*`
  without `notify?: true`. With the ids that are known only the screens of these read again:

      Repo.query!("UPDATE cells SET color = $1 WHERE board_id = $2", [color, board])
      AshLiveVue.changed(Cell, board_id: board)

  In an action that a screen calls, say it where the SQL is: the screens hear it after the act. Anywhere
  else, once it is committed.
  """
  def changed(resource, ids \\ []), do: Notifier.changed(resource, ids)

  @doc """
  Starts the entries `keys` of the run `name` again, the others stay. In the LiveView only: a task
  would get the messages of the runs itself.
  """
  def rerun(socket, name, keys \\ :all) do
    if self() != socket.private.ash_live_vue.pid,
      do: raise(ArgumentError, "rerun(#{inspect(name)}) in a task: call it in the LiveView")

    {kind, ^name} = List.keyfind(parts(socket), name, 1)
    kind.read(name, screen(socket).__ash_part__(name), keys, socket)
  end

  @doc "The parts of the screen, `{kind, name}` (`AshLiveVue.Kind`)."
  def parts(socket), do: screen(socket).__ash_screen__().parts

  defp names(socket),
    do: screen(socket).__ash_screen__().data ++ for({_kind, name} <- parts(socket), do: name)

  # `anew`: those of the names whose old value and whose reading on its way are of no use any more
  defp read(socket, names, anew) do
    if self() == socket.private.ash_live_vue.pid,
      do: socket |> mark_read(names) |> read_here(names, anew),
      else: read_in_task(socket, names, anew)
  end

  defp read_here(socket, names, anew) do
    began = now()

    socket =
      Enum.reduce(names, socket, fn name, socket ->
        case kind(socket, name) do
          :part -> rerun(socket, name)
          :async -> if name in anew, do: read_anew(socket, name), else: read_later(socket, name)
          :data -> read_data(socket, name)
        end
      end)

    # what is read together is shown together: one pause for all of it
    took = now() - began
    here = for n <- names, kind(socket, n) == :data, failures(socket, n) == 0, do: n
    here |> Enum.reduce(socket, &rest(&2, &1, took)) |> wake(1)
  end

  defp read_anew(socket, name),
    do: socket |> stop(name) |> loading(name) |> read_async(name, nil)

  # the rows stay until the new ones come; what is read now is shown, and read once more after it
  defp read_later(socket, name) do
    if is_map_key(socket.private.ash_live_vue.busy, name),
      do:
        socket
        |> update_private(:busy, &put_in(&1[name].again, true))
        |> update_private(:stale, &MapSet.put(&1, name)),
      else: socket |> first_loading(name) |> read_async(name, nil)
  end

  # The answer of a stopped reading is not shown, for another takes its name at once; its query is
  # cancelled, and its connection is free. Not in the sandbox of a test: there all processes have
  # one connection, which would go with the reading.
  defp stop(socket, name) do
    case Map.pop(socket.private.ash_live_vue.busy, name) do
      {nil, _busy} ->
        socket

      {%{slot: slot}, busy} ->
        socket = update_private(socket, :busy, fn _ -> busy end)

        if sandbox?() do
          socket
        else
          socket = cancel_async(socket, {:ash_live_vue, :data, name})
          if slot, do: Slots.give(slot)
          socket
        end
    end
  end

  defp sandbox? do
    Enum.any?(Ecto.Repo.all_running(), fn repo ->
      is_atom(repo) and function_exported?(repo, :config, 0) and
        repo.config()[:pool] == Ecto.Adapters.SQL.Sandbox
    end)
  end

  defp read_async(socket, name, slot) do
    {loader, _opts} = screen(socket).__ash_data__(name)
    assigns = socket.assigns

    work =
      carry(fn ->
        began = now()

        try do
          {loader.(assigns), now() - began}
        after
          if slot, do: Slots.give(slot)
        end
      end)

    socket
    |> update_private(:busy, &Map.put(&1, name, %{slot: slot, again: false}))
    |> start_async({:ash_live_vue, :data, name}, work)
  end

  # The LiveView hears of the task before the task reads: a change after that waits for its end
  # (`handle_info`), so what the task read does not cover a newer value. A task cannot start
  # another one of the LiveView, nor follow a run: these too are left to the LiveView.
  defp read_in_task(socket, names, anew) do
    {here, later} = Enum.split_with(names, &(kind(socket, &1) == :data))
    anew = Enum.filter(anew, &(kind(socket, &1) == :async))
    send(socket.private.ash_live_vue.pid, {:ash_live_vue, :task, self(), here, later, anew})

    Enum.reduce(names, socket, fn name, socket ->
      case kind(socket, name) do
        :part -> socket
        :async -> if name in anew, do: loading(socket, name), else: first_loading(socket, name)
        :data -> read_data(socket, name)
      end
    end)
  end

  # what is read now needs no second reading; while a task loads the screen it does, for the
  # assigns of the task come over it
  defp mark_read(socket, names) do
    %{stale: stale, tasks: tasks} = private = socket.private.ash_live_vue

    stale =
      if tasks == 0,
        do: MapSet.difference(stale, MapSet.new(names)),
        else: names |> Enum.filter(&(kind(socket, &1) == :data)) |> Enum.into(stale)

    put_private(socket, :ash_live_vue, %{private | stale: stale})
  end

  # What others changed is read in turn: at most `Slots.reads/0` screens of the node at once. A
  # screen that has to wait does its other work meanwhile, an act among it.
  defp read_stale(socket) do
    now = now()
    due = for n <- next(socket), due(socket, n) <= now, do: n

    case Enum.split_with(due, &(kind(socket, &1) == :data)) do
      {[], []} ->
        wake(socket, 1)

      {[], later} ->
        Enum.reduce(later, socket, &read_in_turn(&2, [&1])) |> wake(Slots.pause(Slots.reads()))

      {here, _later} ->
        socket = read_in_turn(socket, here)

        if Enum.any?(here, &(&1 in next(socket) and due(socket, &1) <= now)),
          do: wake(socket, Slots.pause(Slots.reads())),
          else: read_stale(socket)
    end
  end

  defp read_in_turn(socket, [name | _] = names) do
    %{read: read} = socket.private.ash_live_vue
    kind = kind(socket, name)

    cond do
      # a run has its own queue; the first reading of a screen loaded in a task does not wait
      kind == :part or (name not in read and failures(socket, name) == 0) ->
        read(socket, names, [])

      slot = Slots.take(Slots.reads(), @slot_ms) ->
        since = socket.private.ash_live_vue.since
        Slots.waited(Slots.reads(), if(since, do: now() - since, else: 0))
        socket = update_private(socket, :since, fn _ -> nil end)

        if kind == :async do
          socket |> mark_read(names) |> read_async(name, slot)
        else
          try do
            read(socket, names, [])
          after
            Slots.give(slot)
          end
        end

      true ->
        update_private(socket, :since, &(&1 || now()))
    end
  end

  # a task and a run take the assigns with them: the data that is read here comes first, unless it
  # cannot be read
  defp next(socket) do
    %{stale: stale, busy: busy} = socket.private.ash_live_vue
    stale = for n <- names(socket), n in stale, not is_map_key(busy, n), do: n
    here = Enum.filter(stale, &(kind(socket, &1) == :data))
    if Enum.any?(here, &(failures(socket, &1) == 0)), do: here, else: stale
  end

  # one timer for all that is stale, in `least` ms or when the first of it is due
  defp wake(socket, least) do
    names = if connected?(socket), do: next(socket), else: []

    if names == [] do
      socket
    else
      at = names |> Enum.map(&due(socket, &1)) |> Enum.min() |> max(now() + least)

      case socket.private.ash_live_vue.timer do
        {_ref, before} when before <= at ->
          socket

        timer ->
          with {ref, _at} <- timer, do: Process.cancel_timer(ref)
          ref = Process.send_after(self(), {:ash_live_vue, :flush}, at, abs: true)
          update_private(socket, :timer, fn _ -> {ref, at} end)
      end
    end
  end

  defp due(socket, name),
    do: socket.private.ash_live_vue.due |> Map.get(name, {now() - 1, 0}) |> elem(0)

  defp failures(socket, name),
    do: socket.private.ash_live_vue.due |> Map.get(name, {0, 0}) |> elem(1)

  defp rest(socket, name, took),
    do: update_private(socket, :due, &Map.put(&1, name, {now() + @rest * took, 0}))

  defp now, do: System.monotonic_time(:millisecond)

  defp update_private(socket, key, fun),
    do: put_private(socket, :ash_live_vue, Map.update!(socket.private.ash_live_vue, key, fun))

  defp kind(socket, name) do
    cond do
      List.keymember?(parts(socket), name, 1) -> :part
      elem(screen(socket).__ash_data__(name), 1)[:async] -> :async
      true -> :data
    end
  end

  defp read_data(socket, name) do
    {loader, _opts} = screen(socket).__ash_data__(name)

    case call(loader, socket, name) do
      {:error, error} -> failed(socket, name, error)
      value -> arrived(socket, name, value)
    end
  end

  # an outage that was raised is one that came back; anything else goes on as it was raised
  defp call(loader, socket, name) do
    loader.(socket.assigns)
  rescue
    error ->
      if read?(socket, name) and Outage.outage?(error),
        do: {:error, error},
        else: reraise(error, __STACKTRACE__)
  catch
    :exit, reason ->
      if read?(socket, name) and Outage.outage?(reason), do: {:error, reason}, else: exit(reason)
  end

  defp read?(socket, name), do: name in socket.private.ash_live_vue.read

  defp arrived(socket, name, value) do
    socket
    |> put(name, value)
    |> update_private(:read, &MapSet.put(&1, name))
    |> update_private(:before, &Map.delete(&1, name))
    |> rest(name, 0)
  end

  defp failed(socket, name, error) do
    away? = Outage.outage?(error)
    told = config(:read_failed)

    cond do
      away? and (read?(socket, name) or told != nil) ->
        socket = if failures(socket, name) == 0, do: tell(socket, told, error), else: socket
        unread(socket, name, error)

      told ->
        tell(socket, told, error)

      true ->
        raise Ash.Error.to_error_class(error)
    end
  end

  defp tell(socket, nil, _error), do: socket
  defp tell(socket, {m, f}, {error, stack}) when is_list(stack), do: apply(m, f, [socket, error])
  defp tell(socket, {m, f}, error) when is_exception(error), do: apply(m, f, [socket, error])

  # an exit, of a call that took too long, is no error yet
  defp tell(socket, {m, f}, error) when is_tuple(error),
    do: apply(m, f, [socket, Ash.Error.to_error_class(Exception.format_exit(error))])

  defp tell(socket, {m, f}, error), do: apply(m, f, [socket, error])

  # the screen shows what it showed and reads again after a pause
  defp unread(socket, name, error) do
    Outage.tell(screen(socket), name, error)
    %{pid: pid, before: before} = socket.private.ash_live_vue
    if self() != pid, do: send(pid, {:ash_live_vue, :unread, name})

    socket
    |> assign_all(before[name] || %{})
    |> update_private(:before, &Map.delete(&1, name))
    |> later(name)
  end

  defp later(socket, name) do
    failures = failures(socket, name) + 1

    socket
    |> update_private(:due, &Map.put(&1, name, {now() + Outage.pause(failures), failures}))
    |> update_private(:stale, &MapSet.put(&1, name))
  end

  defp loading(socket, name) do
    {_loader, opts} = screen(socket).__ash_data__(name)

    if f = opts[:loading],
      do: socket |> remember(name) |> put(name, f.(socket.assigns)),
      else: socket
  end

  defp first_loading(socket, name),
    do: if(read?(socket, name), do: socket, else: loading(socket, name))

  defp remember(socket, name) do
    if read?(socket, name) do
      shown = Map.take(socket.assigns, List.wrap(name))
      update_private(socket, :before, &Map.put_new(&1, name, shown))
    else
      socket
    end
  end

  defp assign_all(socket, values),
    do: Enum.reduce(values, socket, fn {k, v}, s -> assign(s, k, v) end)

  defp put(socket, name, {:ok, value}), do: put(socket, name, value)

  defp put(socket, names, values) when is_list(names),
    do: Enum.reduce(names, socket, &assign(&2, &1, Map.fetch!(values, &1)))

  defp put(socket, name, value), do: assign(socket, name, value)

  ## events

  defp handle_event("ash", _params, %{assigns: %{loaded: false}} = socket),
    do: {:halt, %{ok: false, code: "loading", error: ""}, socket}

  defp handle_event("ash", %{"act" => name, "input" => %{} = input} = params, socket) do
    case screen(socket).__ash_act__(name) do
      nil ->
        stray(socket, "calls act", name, screen(socket).__ash_screen__().acts)
        {:halt, no_act(), socket}

      act ->
        run(act, input, params, socket)
    end
  end

  # before the cancel of an act: an upload is cancelled by the same word
  defp handle_event("ash", %{"part" => name} = payload, socket) do
    with {kind, name} <- Enum.find(parts(socket), &(to_string(elem(&1, 1)) == name)),
         true <- function_exported?(kind, :event, 4),
         nil <- Value.wrong(payload) do
      {reply, socket} = kind.event(name, screen(socket).__ash_part__(name), payload, socket)
      {:halt, reply, socket}
    else
      text when is_binary(text) ->
        {:halt, Act.refusal(%{opts: []}, Value.error(nil, text)), socket}

      _ ->
        stray(socket, "asks for", name, Keyword.values(parts(socket)))
        {:halt, %{ok: false, code: "bad_event", error: ""}, socket}
    end
  end

  defp handle_event("ash", %{"cancel" => id}, socket),
    do: {:halt, %{ok: true}, cancel_async(socket, {:ash_live_vue, :act, id})}

  defp handle_event("ash", %{"set" => %{} = values}, socket) do
    screen = screen(socket)
    known = Map.new(screen.__ash_screen__().state, &{Act.camel(&1), &1})
    given = for {k, v} <- values, name = known[k], v != socket.assigns[name], do: {name, v}
    for {k, _} <- values, known[k] == nil, do: stray(socket, "sets", k, Map.keys(known))

    bad = for {k, v} <- given, why = not_taken(screen.__ash_state__(k), v), do: {k, v, why}

    if bad == [] do
      Contract.state!(screen, given)

      {:halt, %{ok: true},
       socket |> Phoenix.Component.assign(given) |> refresh(Keyword.keys(given))}
    else
      for {name, value, {_text, note}} <- bad do
        :state
        |> screen.__ash_at__(name)
        |> Mistake.new("the page sets #{inspect(name)} to #{Mistake.kind(value)}",
          word: name,
          note: note
        )
        |> Mistake.warn()
      end

      [{name, _value, {text, _note}} | _] = bad

      error =
        if text == "",
          do: "",
          else: Act.refusal(%{opts: []}, Value.error(name, text)).error

      {:halt, %{ok: false, code: "invalid", error: error, field: Act.camel(name)}, socket}
    end
  end

  # the form of a file input (`AshLiveVue.Upload`): LiveView has taken what was picked
  defp handle_event("ash", %{"_target" => _}, socket), do: {:halt, %{ok: true}, socket}

  # whose queue it is: acts kept in the browser are not sent for another person
  defp handle_event("ash", %{"who" => _}, socket),
    do: {:halt, %{ok: true, who: Act.owner(socket.assigns)}, socket}

  defp handle_event("ash", _params, socket),
    do: {:halt, %{ok: false, code: "bad_event", error: ""}, socket}

  # an event of a page older than this server: refused, where the screen has no handler of its
  # own; one named as an act is the event that the act took the place of
  defp handle_event(event, _params, socket) do
    screen = screen(socket)

    if function_exported?(screen, :handle_event, 3) and screen.__ash_act__(event) == nil,
      do: {:cont, socket},
      else: {:halt, no_act(), socket}
  end

  defp no_act, do: Act.refusal(%{opts: []}, %NoAct{})

  # a page opened before a deploy, or a mistake in this one: the log says which name it is
  defp stray(socket, does, name, names) do
    screen = screen(socket)

    Mistake.warn(
      Mistake.new(
        nil,
        "the page #{does} #{Mistake.given(name)}, #{inspect(screen)} declares no such",
        note: "it has #{Mistake.list(names)}",
        help: Mistake.near(name, names)
      )
    )
  end

  # {what the person is told, what the log is}: of a wrong kind only the log, it is a mistake of the page
  defp not_taken({default, opts}, value) do
    cond do
      text = Value.wrong(value) ->
        {text, "it #{text}"}

      check = opts[:check] ->
        if not check.(value), do: {"", "its `check:` refuses that"}

      opts[:type] || same_kind?(default, value) ->
        nil

      true ->
        {"", "its default is #{inspect(default, limit: 5)}, and only that kind is taken"}
    end
  end

  # the kinds that `AshLiveVue.Gen` writes into the type of a state
  defp same_kind?(default, value) when is_boolean(default), do: is_boolean(value)
  defp same_kind?(default, value) when is_number(default), do: is_number(value)
  defp same_kind?(default, value) when is_binary(default), do: is_binary(value)
  defp same_kind?(default, value) when is_map(default), do: is_map(value)
  defp same_kind?(_default, _value), do: true

  defp run(%Act{opts: opts} = act, input, params, socket) do
    assigns = socket.assigns

    if opts[:async] do
      id = params["id"]

      work =
        carry(fn ->
          {reply, touched} =
            Notifier.watch(fn -> Act.run(act, input, assigns, nil, params["was"]) end)

          {act.name, reply, touched}
        end)

      {:halt, %{ok: true, later: id}, start_async(socket, {:ash_live_vue, :act, id}, work)}
    else
      case Upload.fill(act, socket) do
        {:ok, filled} ->
          {reply, touched} =
            Notifier.watch(fn ->
              Act.run(filled, input, assigns, opts[:once] && params["once"], params["was"])
            end)

          if reply.ok, do: Upload.take(socket, act)
          {result, reply} = Map.pop(reply, :result)
          Contract.answer!(screen(socket), act.name, reply)
          {:halt, reply, settle(socket, act, reply, touched, result)}

        {:error, error} ->
          {:halt, Act.refusal(act, error), socket}
      end
    end
  end

  # a refused act reads its data again too: the page may have shown something already gone
  defp settle(socket, act, reply, touched, result) do
    socket = refresh_after(socket, if(reply.ok, do: touched, else: [act.resource | touched]))
    if reply.ok, do: Act.then(act, reply.data, result, socket), else: socket
  end

  # The act is carried out, so it is answered, whatever becomes of the data. What fails for good
  # is read once more after the answer, and fails there as after a change of another person.
  defp refresh_after(socket, sources) do
    refresh(socket, sources)
  catch
    _kind, _reason ->
      send(self(), {:ash_live_vue, :again, sources})
      socket
  end

  ## changes made elsewhere

  defp handle_info({:ash_live_vue, :changed, change}, socket) do
    found = for n <- names(socket), stale?(socket, n, [change]), do: n
    socket = update_private(socket, :stale, &Enum.into(found, &1))
    {:halt, if(found == [], do: socket, else: wake(socket, @flush_ms))}
  end

  defp handle_info({:ash_live_vue, :flush}, socket) do
    socket = update_private(socket, :timer, fn _ -> nil end)

    if socket.private.ash_live_vue.tasks == 0,
      do: {:halt, read_stale(socket)},
      else: {:halt, socket}
  end

  defp handle_info({:ash_live_vue, :again, sources}, socket),
    do: {:halt, refresh(socket, sources)}

  # a task that reads for the screen could not
  defp handle_info({:ash_live_vue, :unread, name}, socket), do: {:halt, later(socket, name)}

  defp handle_info({:ash_live_vue, :task, pid, here, later, anew}, socket) do
    Process.monitor(pid, tag: {:ash_live_vue, :task_done, here, anew})
    socket = Enum.reduce(anew, socket, &remember(&2, &1))
    %{stale: stale, tasks: tasks} = private = socket.private.ash_live_vue
    private = %{private | stale: Enum.into(later, stale), tasks: tasks + 1}
    {:halt, put_private(socket, :ash_live_vue, private)}
  end

  # a task sends its result before it ends: the assigns it loaded are in the socket by now
  defp handle_info(
         {{:ash_live_vue, :task_done, here, anew}, _ref, :process, _pid, reason},
         socket
       ) do
    %{tasks: tasks} = private = socket.private.ash_live_vue
    socket = put_private(socket, :ash_live_vue, %{private | tasks: tasks - 1})

    # a quick one was over before it was looked at: `:noproc`
    socket =
      if reason in [:normal, :noproc],
        do:
          socket
          |> update_private(:read, &Enum.into(here, &1))
          |> mark_read(anew)
          |> then(&Enum.reduce(anew, &1, fn name, socket -> read_anew(socket, name) end)),
        else: socket

    cond do
      tasks > 1 ->
        {:halt, socket}

      # the load failed: there is nothing to read the data by
      reason != :normal and socket.assigns[:loaded] == false ->
        private = %{socket.private.ash_live_vue | stale: MapSet.new()}
        {:halt, put_private(socket, :ash_live_vue, private)}

      true ->
        {:halt, read_stale(socket)}
    end
  end

  # every part hears it: two of them may wait for one run
  defp handle_info(message, socket) do
    screen = screen(socket)

    {socket, taken?} =
      Enum.reduce(parts(socket), {socket, false}, fn {kind, name}, {socket, taken?} ->
        case kind.info(name, screen.__ash_part__(name), message, socket) do
          {:ok, socket} -> {socket, true}
          :other -> {socket, taken?}
        end
      end)

    if taken? and not function_exported?(screen, :handle_info, 2),
      do: {:halt, socket},
      else: {:cont, socket}
  end

  ## tasks

  defp handle_async({:ash_live_vue, :data, name}, result, socket) do
    {reading, busy} = Map.pop(socket.private.ash_live_vue.busy, name, %{again: false})
    socket = update_private(socket, :busy, fn _ -> busy end)

    socket =
      case result do
        {:ok, {{:error, error}, _took}} -> failed_later(socket, name, error)
        {:ok, {value, took}} -> socket |> arrived(name, value) |> rest(name, took)
        {:exit, reason} -> died_later(socket, name, reason)
      end

    # the person's own change waits neither for a turn nor for the pause
    socket =
      if reading.again and failures(socket, name) == 0,
        do: socket |> mark_read([name]) |> read_async(name, nil),
        else: socket

    {:halt, wake(socket, 1)}
  end

  defp handle_async({:ash_live_vue, :act, id}, result, socket) do
    {reply, touched} =
      case result do
        {:ok, {name, reply, touched}} ->
          Contract.answer!(screen(socket), name, reply)
          {reply, touched}

        {:exit, {:shutdown, :cancel}} ->
          {%{ok: false, code: "cancelled", error: ""}, []}

        {:exit, reason} ->
          {Act.refusal(%{opts: []}, died(socket, "an act", reason)), []}
      end

    {:halt, socket |> refresh_after(touched) |> push_event("ash:done", %{id: id, reply: reply})}
  end

  defp handle_async(_name, _result, socket), do: {:cont, socket}

  # The screen is open by now: it keeps what it shows and says that the read failed. Of an outage
  # it says so only when there is nothing to show; what a person may no longer read does not stay.
  defp failed_later(socket, name, error) do
    away? = Outage.outage?(error)

    cond do
      config(:read_failed) != nil or
          (read?(socket, name) and (away? or Outage.forbidden?(error))) ->
        failed(socket, name, error)

      away? and failures(socket, name) > 0 ->
        unread(socket, name, error)

      true ->
        socket = put_flash(socket, :error, Act.refusal(%{opts: []}, error).error)
        if away?, do: unread(socket, name, error), else: socket
    end
  end

  defp died_later(socket, name, reason) do
    {_loader, opts} = screen(socket).__ash_data__(name)
    away? = Outage.outage?(reason)

    cond do
      away? and (read?(socket, name) or failures(socket, name) > 0) ->
        failed_later(socket, name, reason)

      f = opts[:failed] ->
        socket = put(socket, name, f.(socket.assigns, reason))
        if away?, do: unread(socket, name, reason), else: socket

      Outage.forbidden?(reason) ->
        {error, _stack} = reason
        failed_later(socket, name, error)

      true ->
        socket = failed_later(socket, name, died(socket, "data #{inspect(name)}", reason))
        if away?, do: unread(socket, name, reason), else: socket
    end
  end

  # the log gets the reason, the person the general words for an unknown error
  defp died(socket, what, reason) do
    Logger.error("#{what} of #{inspect(screen(socket))} died: #{Exception.format_exit(reason)}")
    Act.unknown()
  end

  ## what is stale

  defp stale?(socket, name, sources) do
    Enum.any?(on(screen(socket), name), fn on ->
      Enum.any?(sources, &match_source?(on, &1, socket.assigns))
    end)
  end

  defp match_source?({resource, owner}, {resource, keys}, assigns),
    # `changed/2` may leave an id out
    do: Enum.all?(owner, fn {key, f} -> not is_map_key(keys, key) or keys[key] == f.(assigns) end)

  defp match_source?({resource, _owner}, resource, _assigns), do: true
  defp match_source?(resource, {resource, _keys}, _assigns), do: true
  defp match_source?(source, source, _assigns), do: true
  defp match_source?(_on, _source, _assigns), do: false

  @doc false
  def on(screen, name) do
    part? = List.keymember?(screen.__ash_screen__().parts, name, 1)
    opts = if part?, do: screen.__ash_part__(name), else: elem(screen.__ash_data__(name), 1)
    Keyword.get(opts, :on, [])
  end

  @doc false
  def resource({resource, _owner}), do: resource

  def resource(name) when is_atom(name),
    do: if(match?("Elixir." <> _, Atom.to_string(name)), do: name)

  defp screen(socket), do: socket.private.ash_live_vue.screen

  defp carry(fun) do
    case config(:carry) do
      nil -> fun
      {m, f} -> apply(m, f, [fun])
    end
  end

  @doc false
  def config(key), do: Application.get_env(:ash_live_vue, key)
end
