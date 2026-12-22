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
      (assigns, reason -> value) when the task died.

  ## act

  `act name, Resource, :action, opts`. An update or a destroy finds its record by `id`, under the
  person's own rights.

    * `:refused` - the words for a refusal by a policy; read at each call, so `t("...")` fits;
      `use AshLiveVue, refused: t("...")` for every act that has none
    * `:add` - assigns -> inputs that the server fills in; the page neither sees nor sends them
    * `:read` - the read action that finds the record, when the primary one does not see it
      (an archived one)
    * `:show` - (result, assigns) -> the answer for the page, when the result itself is not one;
      `{:error, error}` refuses; of a destroy, the result is the record that is gone
    * `:returns` - the type of the answer: `{type, constraints}` of Ash, or `{:ts, "Row[]", "@/lib/rows"}`
    * `:then` - (answer, socket) -> socket, for a navigation
    * `:instant` - the page shows an update or a destroy at once and takes it back on a refusal
    * `:once` - the page repeats the call until it is answered, and it is carried out once
    * `:async` - runs in a task: the screen stays alive, the page may cancel

  ## state

  `state name, default, opts`: a value the page sets (`set({ offset: 200 })`); data that names it in
  its `:on` is read again when it changes. It comes from the page as it is: `:check`
  (value -> boolean) refuses what is not one. `:type` - its TypeScript, `{:ts, "Sort", "@/lib/sort"}`.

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
    * `:runner` - see `AshLiveVue.Run`, also for entries of the application's own (`:ids`, `:next`)

  ## Beside them

  `handle_event`, `handle_info` and `handle_async` of the screen work as without the library.
  An event named as an act does not reach `handle_event`: a page opened before the deploy that
  made it an act gets a refusal.
  A kind of declaration of the application's own: `AshLiveVue.Kind`.

  ## config

      config :ash_live_vue,
        pubsub: MyApp.PubSub,
        repo: MyApp.Repo,                        # for once
        error: {MyAppWeb.ErrorText, :from},      # (error, refused) -> text
        read_failed: {MyAppWeb.Load, :failed},   # (socket, error) -> socket
        runner: MyApp.Runs,                      # for run
        carry: {MyApp.Scope, :carry}             # wraps the function of a task
  """
  import Phoenix.Component, only: [assign: 3]
  import Phoenix.LiveView

  alias AshLiveVue.{Act, Notifier}

  @flush_ms 50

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
          part: 3
        ]

      Module.register_attribute(__MODULE__, :ash_parts, accumulate: true)
      Module.register_attribute(__MODULE__, :ash_data, accumulate: true)
      Module.register_attribute(__MODULE__, :ash_acts, accumulate: true)
      Module.register_attribute(__MODULE__, :ash_state, accumulate: true)
      @ash_screen unquote(Keyword.delete(opts, :refused))
      # read at each call: the words are in the language of the person
      def __ash_refused__, do: unquote(opts[:refused])
      @before_compile AshLiveVue
      on_mount({AshLiveVue, __MODULE__})
    end
  end

  defmacro data(names, loader, opts \\ []) do
    quote do
      @ash_data unquote(names)
      def __ash_data__(unquote(names)), do: {unquote(loader), unquote(opts)}
    end
  end

  defmacro act(name, resource, action, opts \\ []) do
    quote do
      @ash_acts unquote(name)
      def __ash_act__(unquote(to_string(name))),
        do: %Act{
          name: unquote(name),
          resource: unquote(resource),
          action: unquote(action),
          opts: Keyword.put_new(unquote(opts), :refused, __ash_refused__())
        }
    end
  end

  defmacro state(name, default, opts \\ []) do
    quote do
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

  @doc "Declares a part of a kind (`AshLiveVue.Kind`)."
  defmacro part(kind, name, opts) do
    quote do
      @ash_parts {unquote(kind), unquote(name)}
      def __ash_part__(unquote(name)), do: unquote(opts)
    end
  end

  defmacro __before_compile__(env) do
    acts = Module.get_attribute(env.module, :ash_acts)
    if acts != Enum.uniq(acts), do: raise(CompileError, description: "two acts of one name")

    quote do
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
      put_private(socket, :ash_live_vue, %{screen: screen, stale: MapSet.new(), kept: %{}})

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

  @doc "Starts the entries `keys` of the run `name` again, the others stay."
  def rerun(socket, name, keys \\ :all) do
    {kind, ^name} = List.keyfind(parts(socket), name, 1)
    kind.read(name, screen(socket).__ash_part__(name), keys, socket)
  end

  @doc "The parts of the screen, `{kind, name}` (`AshLiveVue.Kind`)."
  def parts(socket), do: screen(socket).__ash_screen__().parts

  defp names(socket),
    do: screen(socket).__ash_screen__().data ++ for({_kind, name} <- parts(socket), do: name)

  defp read(socket, names) do
    parts = parts(socket)

    Enum.reduce(names, socket, fn name, socket ->
      if List.keymember?(parts, name, 1), do: rerun(socket, name), else: read_data(socket, name)
    end)
  end

  defp read_data(socket, name) do
    {loader, opts} = screen(socket).__ash_data__(name)

    if opts[:async] do
      assigns = socket.assigns
      socket = if f = opts[:loading], do: put(socket, name, f.(assigns)), else: socket
      start_async(socket, {:ash_live_vue, :data, name}, carry(fn -> loader.(assigns) end))
    else
      put(socket, name, loader.(socket.assigns))
    end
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
      nil -> {:halt, %{ok: false, code: "no_act", error: "no act #{name}"}, socket}
      act -> run(act, input, params, socket)
    end
  end

  defp handle_event("ash", %{"cancel" => id}, socket),
    do: {:halt, %{ok: true}, cancel_async(socket, {:ash_live_vue, :act, id})}

  defp handle_event("ash", %{"set" => %{} = values}, socket) do
    screen = screen(socket)
    known = Map.new(screen.__ash_screen__().state, &{Act.camel(&1), &1})
    given = for {k, v} <- values, name = known[k], v != socket.assigns[name], do: {name, v}

    good? = fn {name, value} ->
      check = elem(screen.__ash_state__(name), 1)[:check]
      check == nil or check.(value)
    end

    if Enum.all?(given, good?) do
      {:halt, %{ok: true},
       socket |> Phoenix.Component.assign(given) |> refresh(Keyword.keys(given))}
    else
      {:halt, %{ok: false, code: "invalid", error: ""}, socket}
    end
  end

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
      else: {:halt, %{ok: false, code: "no_act", error: ""}, socket}
  end

  defp run(%Act{opts: opts} = act, input, params, socket) do
    assigns = socket.assigns

    if opts[:async] do
      id = params["id"]
      work = carry(fn -> Notifier.watch(fn -> Act.run(act, input, assigns) end) end)
      {:halt, %{ok: true, later: id}, start_async(socket, {:ash_live_vue, :act, id}, work)}
    else
      {reply, touched} =
        Notifier.watch(fn -> Act.run(act, input, assigns, opts[:once] && params["once"]) end)

      {:halt, reply, settle(socket, act, reply, touched)}
    end
  end

  # a refused act reads its data again too: the page may have shown something already gone
  defp settle(socket, act, reply, touched) do
    socket = refresh(socket, if(reply.ok, do: touched, else: [act.resource]))
    if reply.ok && act.opts[:then], do: act.opts[:then].(reply.data, socket), else: socket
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
    %{stale: stale} = private = socket.private.ash_live_vue
    socket = put_private(socket, :ash_live_vue, %{private | stale: MapSet.new()})
    names = for n <- names(socket), n in stale, do: n
    {:halt, read(socket, names)}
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
        {:halt, put(socket, name, value)}

      {:exit, reason} ->
        value =
          if f = opts[:failed], do: f.(socket.assigns, reason), else: {:error, inspect(reason)}

        {:halt, put(socket, name, value)}
    end
  end

  defp handle_async({:ash_live_vue, :act, id}, result, socket) do
    {reply, touched} =
      case result do
        {:ok, done} -> done
        {:exit, {:shutdown, :cancel}} -> {%{ok: false, code: "cancelled", error: ""}, []}
        {:exit, reason} -> {Act.refusal(%{opts: []}, inspect(reason)), []}
      end

    socket = if reply.ok, do: refresh(socket, touched), else: socket
    {:halt, push_event(socket, "ash:done", %{id: id, reply: reply})}
  end

  defp handle_async(_name, _result, socket), do: {:cont, socket}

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
