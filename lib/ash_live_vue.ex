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
      `{Resource, user_id: &(&1.current_user.id)}` for the records of one owner, and names of assigns.
      A change made by anybody, on any node, reads the value again.
    * `:async` - read it in a task; `:loading` (assigns -> value) is shown meanwhile, `:failed`
      (assigns, reason -> value) when the task died; without it the log gets the reason, the person
      general words.

  `load/1` and `refresh/2` also work in a task that loads the screen and gives its assigns back
  (`start_async`). The `:async` data and the runs start in the LiveView when that task is done, and
  what changed meanwhile is read again then.

  ## act

  `act name, Resource, :action, opts`. An update or a destroy finds its record by `id`, under the
  person's own rights. The resource must have an authorizer: without one anybody may call it.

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

  ## state

  `state name, default, opts`: a value the page sets (`set({ offset: 200 })`); data that names it in
  its `:on` is read again when it changes. A value of another kind than the default (a text for a
  number) is refused; `:check` (value -> boolean) decides instead. `:type` - its TypeScript,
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
        runner: MyApp.Runs,                      # for run
        carry: {MyApp.Scope, :carry}             # wraps the function of a task

  All but `pubsub` may be left out. Without `error` the page gets short English texts: of a check
  that failed, its message; of a failure, only that there was one. An action refuses in words with
  `AshLiveVue.Refusal`. An error about one input of the page names it: `field` of the refusal; for an
  error of its own the application gives `{text, field}`. Without `read_failed` a failed `async` read is a flash, any other raises.
  """
  import Phoenix.Component, only: [assign: 3]
  import Phoenix.LiveView

  require Logger

  alias AshLiveVue.{Act, Contract, Mistake, NoAct, Notifier, Upload}

  @flush_ms 50
  @task_done {:ash_live_vue, :task_done}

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
  def load(socket), do: read(socket, names(socket))

  @doc "Reads the data and starts the runs that name one of the `sources` (resources, assigns) in `:on`."
  def refresh(socket, sources) do
    sources = List.wrap(sources)
    read(socket, for(n <- names(socket), stale?(socket, n, sources), do: n))
  end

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

  defp read(socket, names) do
    if self() == socket.private.ash_live_vue.pid,
      do: socket |> mark_read(names) |> read_here(names),
      else: read_in_task(socket, names)
  end

  defp read_here(socket, names) do
    Enum.reduce(names, socket, fn name, socket ->
      case kind(socket, name) do
        :part ->
          rerun(socket, name)

        :async ->
          {loader, _opts} = screen(socket).__ash_data__(name)
          assigns = socket.assigns
          work = carry(fn -> loader.(assigns) end)
          socket |> loading(name) |> start_async({:ash_live_vue, :data, name}, work)

        :data ->
          read_data(socket, name)
      end
    end)
  end

  # The LiveView hears of the task before the task reads: a change after that waits for its end
  # (`handle_info`), so what the task read does not cover a newer value. A task cannot start
  # another one of the LiveView, nor follow a run: these too are left to the LiveView.
  defp read_in_task(socket, names) do
    later = Enum.reject(names, &(kind(socket, &1) == :data))
    send(socket.private.ash_live_vue.pid, {:ash_live_vue, :task, self(), later})

    Enum.reduce(names, socket, fn name, socket ->
      case kind(socket, name) do
        :part -> socket
        :async -> loading(socket, name)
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

  defp read_stale(socket) do
    stale = socket.private.ash_live_vue.stale
    read(socket, for(n <- names(socket), n in stale, do: n))
  end

  defp kind(socket, name) do
    cond do
      List.keymember?(parts(socket), name, 1) -> :part
      elem(screen(socket).__ash_data__(name), 1)[:async] -> :async
      true -> :data
    end
  end

  defp read_data(socket, name) do
    {loader, _opts} = screen(socket).__ash_data__(name)
    put(socket, name, loader.(socket.assigns))
  end

  defp loading(socket, name) do
    {_loader, opts} = screen(socket).__ash_data__(name)
    if f = opts[:loading], do: put(socket, name, f.(socket.assigns)), else: socket
  end

  defp put(socket, name, {:ok, value}), do: put(socket, name, value)

  defp put(socket, _name, {:error, error}) do
    case config(:read_failed) do
      nil -> raise Ash.Error.to_error_class(error)
      {m, f} -> apply(m, f, [socket, error])
    end
  end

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
         true <- function_exported?(kind, :event, 4) do
      {reply, socket} = kind.event(name, screen(socket).__ash_part__(name), payload, socket)
      {:halt, reply, socket}
    else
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

    good? = fn {name, value} ->
      {default, opts} = screen.__ash_state__(name)

      cond do
        check = opts[:check] -> check.(value)
        opts[:type] -> true
        true -> same_kind?(default, value)
      end
    end

    bad = Enum.reject(given, good?)

    if bad == [] do
      Contract.state!(screen, given)

      {:halt, %{ok: true},
       socket |> Phoenix.Component.assign(given) |> refresh(Keyword.keys(given))}
    else
      for {name, value} <- bad do
        {default, opts} = screen.__ash_state__(name)

        :state
        |> screen.__ash_at__(name)
        |> Mistake.new("the page sets #{inspect(name)} to #{Mistake.kind(value)}",
          word: name,
          note:
            if(opts[:check],
              do: "its `check:` refuses that",
              else: "its default is #{inspect(default, limit: 5)}, and only that kind is taken"
            )
        )
        |> Mistake.warn()
      end

      {:halt, %{ok: false, code: "invalid", error: ""}, socket}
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
          {reply, touched} = Notifier.watch(fn -> Act.run(act, input, assigns) end)
          {act.name, reply, touched}
        end)

      {:halt, %{ok: true, later: id}, start_async(socket, {:ash_live_vue, :act, id}, work)}
    else
      case Upload.fill(act, socket) do
        {:ok, filled} ->
          {reply, touched} =
            Notifier.watch(fn ->
              Act.run(filled, input, assigns, opts[:once] && params["once"])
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
    socket = refresh(socket, if(reply.ok, do: touched, else: [act.resource | touched]))
    if reply.ok, do: Act.then(act, reply.data, result, socket), else: socket
  end

  ## changes made elsewhere

  defp handle_info({:ash_live_vue, :changed, change}, socket) do
    found = for n <- names(socket), stale?(socket, n, [change]), do: n
    %{stale: stale} = private = socket.private.ash_live_vue

    if found != [] and MapSet.size(stale) == 0,
      do: Process.send_after(self(), {:ash_live_vue, :flush}, @flush_ms)

    stale = MapSet.union(stale, MapSet.new(found))
    {:halt, put_private(socket, :ash_live_vue, %{private | stale: stale})}
  end

  defp handle_info({:ash_live_vue, :flush}, socket) do
    if socket.private.ash_live_vue.tasks == 0,
      do: {:halt, read_stale(socket)},
      else: {:halt, socket}
  end

  defp handle_info({:ash_live_vue, :task, pid, later}, socket) do
    Process.monitor(pid, tag: @task_done)
    %{stale: stale, tasks: tasks} = private = socket.private.ash_live_vue
    private = %{private | stale: Enum.into(later, stale), tasks: tasks + 1}
    {:halt, put_private(socket, :ash_live_vue, private)}
  end

  # a task sends its result before it ends: the assigns it loaded are in the socket by now
  defp handle_info({@task_done, _ref, :process, _pid, reason}, socket) do
    %{tasks: tasks} = private = socket.private.ash_live_vue
    socket = put_private(socket, :ash_live_vue, %{private | tasks: tasks - 1})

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
    {_loader, opts} = screen(socket).__ash_data__(name)

    case result do
      {:ok, value} ->
        {:halt, put_later(socket, name, value)}

      {:exit, reason} ->
        value =
          if f = opts[:failed],
            do: f.(socket.assigns, reason),
            else: {:error, died(socket, "data #{inspect(name)}", reason)}

        {:halt, put_later(socket, name, value)}
    end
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

    {:halt, socket |> refresh(touched) |> push_event("ash:done", %{id: id, reply: reply})}
  end

  defp handle_async(_name, _result, socket), do: {:cont, socket}

  # the screen is open by now: it keeps what it shows and says that the read failed
  defp put_later(socket, name, {:error, error}) do
    if config(:read_failed),
      do: put(socket, name, {:error, error}),
      else: put_flash(socket, :error, Act.refusal(%{opts: []}, error).error)
  end

  defp put_later(socket, name, value), do: put(socket, name, value)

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
    do: Enum.all?(owner, fn {key, f} -> Map.get(keys, key) == f.(assigns) end)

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
