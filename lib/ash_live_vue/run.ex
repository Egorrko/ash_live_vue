defmodule AshLiveVue.Run do
  @moduledoc """
  Long queries whose results come later as messages (`run` of `AshLiveVue`).

  How the application runs a query is its own: `config :ash_live_vue, runner: MyApp.Runs`, or
  `:runner` of one `run`, a module of this behaviour.

  Two entries, also of two `run`s, may wait for one id: each hears it, and it is released when
  neither needs it. Closing the screen releases nothing: the runner has to watch its subscribers.

  ## An answer that comes in parts

  A runner that says `{:part, part}` shows the answer while it is written: `:part` of the `run`
  puts it into the value (a text is appended without it), `{:done, result}` puts the whole in its
  place, a failure or a stop leaves what has come.

      run :answer, runner: MyApp.Answers, part: &Answer.add/2

  A question that is saved, or costs money, is an act; its `:then` hands the answer over:

      act :ask, Chat, :ask, then: &asked/3

      defp asked(_answer, socket, chat),
        do: Run.start(socket, :answer, [{chat.id, {:ok, chat.__metadata__.run}, nil}])

  `stop: true` lets the page stop an entry: `stop("answer", key)`. A stop that has to be saved is
  an act too, with `stop/3` or `drop/3` in its `:then`.

  ## What the page asks for

  `ask: f` lets the page start entries itself, with options: a tile scrolled into view, one read
  past the cache, the next page of a result.

      run :tiles, start, ask: &Tiles.asked/3, ask_type: {:ts, "TileAsk", "@/lib/tiles"}

      await ask("tiles", [id], { offset: 200 })

  `f` gets the socket, the keys and the options (string keys) and returns the socket, after
  `rerun`, `put/3` or `start/3`; or `{:error, error}`, a refusal as of an act. Keys and options
  come from the page: `f` checks them, and what a person may read is still decided where the query
  starts. `:ask_type` is the TypeScript of the options, without it there are none.

  ## Entries of the application's own

  A result with pages, or made of several queries, is more than `%{status, value}`. With `:ids` and
  `:next` instead of `start` the application makes the entries, `put/3` and `drop/3` change them, and
  the screen still subscribes, follows and releases:

      run :tiles, ids: &Tile.ids/1, next: &Tile.next/4

    * `:ids` - entry -> the ids it waits for
    * `:next` - (entry, message, key, assigns) -> the entry after a message of one of them
    * `:changed` - (socket, key, old, new) -> socket, after such a message
    * `:stop` - entry -> the stopped entry; one that is not going stays as it is
  """
  @behaviour AshLiveVue.Kind

  import Phoenix.Component, only: [assign: 3]

  require Logger

  alias AshLiveVue.{Act, Kind}

  @type event ::
          :running
          | {:queued, integer()}
          | {:part, term()}
          | {:done, term()}
          | {:failed, term()}
          | :cancelled

  @doc "A message of the runner as the id of the run and what happened; nil for any other message."
  @callback event(message :: term()) :: {id :: term(), event()} | nil

  @doc "The screen no longer waits for the run."
  @callback release(id :: term()) :: term()

  @impl Kind
  def init(name, opts, socket), do: store(socket, name, opts, %{})

  @impl Kind
  def read(name, opts, keys, socket) do
    if opts[:start] && Phoenix.LiveView.connected?(socket) do
      started = opts[:start].(socket.assigns, keys)
      rest = if keys == :all, do: %{}, else: Map.drop(Kind.kept(socket, name), keys)
      replace(socket, name, opts, Map.merge(rest, entries(socket, name, opts, started)))
    else
      socket
    end
  end

  @doc "Puts runs started elsewhere, by an act: the list that `start` of the `run` returns."
  def start(socket, name, started) do
    opts = opts(socket, name)
    entries = entries(socket, name, opts, started)
    replace(socket, name, opts, Map.merge(Kind.kept(socket, name), entries))
  end

  @doc "Stops the entries `keys` (or `:all`) that are going: released, `\"cancelled\"`, the value stays."
  def stop(socket, name, keys \\ :all) do
    opts = opts(socket, name)
    stopped = if is_function(opts[:stop]), do: opts[:stop], else: &stopped(&1, opts)

    kept =
      Map.new(Kind.kept(socket, name), fn {key, {entry, ids}} ->
        new = if keys == :all or key in keys, do: stopped.(entry), else: entry
        {key, {new, if(new == entry, do: ids, else: [])}}
      end)

    replace(socket, name, opts, kept)
  end

  defp stopped(%{status: status} = entry, opts) when status in ["running", "queued"],
    do: on(:cancelled, entry, opts)

  defp stopped(entry, _opts), do: entry

  @impl Kind
  def event(name, opts, %{"stop" => asked}, socket) when asked == true or is_list(asked) do
    if opts[:stop] do
      # the page knows a key as text
      keys =
        for {key, _} <- Kind.kept(socket, name), asked == true or to_string(key) in asked, do: key

      {%{ok: true}, stop(socket, name, keys)}
    else
      {%{ok: false, code: "forbidden", error: ""}, socket}
    end
  end

  def event(name, opts, %{"ask" => keys} = payload, socket) when is_list(keys) do
    options = payload["with"] || %{}

    cond do
      opts[:ask] == nil ->
        {%{ok: false, code: "forbidden", error: ""}, socket}

      not (is_map(options) and Enum.all?(keys, &is_binary/1)) ->
        {%{ok: false, code: "bad_event", error: ""}, socket}

      true ->
        AshLiveVue.Contract.ask!(socket.private.ash_live_vue.screen, name, options)
        asked(name, opts, Enum.uniq(keys), options, socket)
    end
  end

  def event(_name, _opts, _payload, socket),
    do: {%{ok: false, code: "bad_event", error: ""}, socket}

  # as an act that raises: the screen lives, the page gets a refusal that says nothing of the cause
  defp asked(name, opts, keys, options, socket) do
    case opts[:ask].(socket, keys, options) do
      {:error, error} -> {Act.refusal(%{opts: opts}, error), socket}
      %Phoenix.LiveView.Socket{} = socket -> {%{ok: true}, socket}
    end
  rescue
    error ->
      Logger.error(
        "ask of run #{inspect(name)} raised: " <>
          Exception.format(:error, error, __STACKTRACE__),
        crash_reason: {error, __STACKTRACE__}
      )

      {Act.refusal(%{opts: opts}, Act.unknown()), socket}
  end

  @doc "Puts entries of the application's own (`key => entry`); the runs they no longer wait for are released."
  def put(socket, name, entries) do
    opts = opts(socket, name)
    replace(socket, name, opts, Map.merge(Kind.kept(socket, name), held(entries, opts)))
  end

  @doc "Puts an entry that waits for nothing: its runs are released, what it shows stays."
  def leave(socket, name, key, entry) do
    kept = Map.put(Kind.kept(socket, name), key, {entry, []})
    replace(socket, name, opts(socket, name), kept)
  end

  @doc "Takes the entries `keys` (or `:all`) off the screen and releases their runs."
  def drop(socket, name, keys \\ :all) do
    kept = if keys == :all, do: %{}, else: Map.drop(Kind.kept(socket, name), keys)
    replace(socket, name, opts(socket, name), kept)
  end

  @impl Kind
  def info(name, opts, message, socket) do
    kept = Kind.kept(socket, name)

    with {id, event} <- runner(opts).event(message),
         [_ | _] = waiting <- for({key, {_, ids}} <- kept, id in ids, do: key) do
      {:ok, Enum.reduce(waiting, socket, &next(&2, name, opts, &1, message, event))}
    else
      _ -> :other
    end
  end

  defp next(socket, name, opts, key, message, event) do
    kept = Kind.kept(socket, name)
    {old, ids} = kept[key]

    new =
      if f = opts[:next],
        do: f.(old, message, key, socket.assigns),
        else: on(event, old, opts)

    socket = store(socket, name, opts, Map.put(kept, key, {new, ids}))
    if f = opts[:changed], do: f.(socket, key, old, new), else: socket
  end

  defp entries(socket, name, opts, started) do
    old = Kind.kept(socket, name)

    started
    |> Map.new(fn {key, run, info} -> {key, entry(run, info, entry_of(old, key), opts)} end)
    |> held(opts)
  end

  # the value on screen stays while its own query is asked again; with `keep: true` also
  # while another query takes its place
  defp entry({:ok, id}, info, old, opts) do
    same? = old != nil and old.id == id
    value = if old && (same? or opts[:keep]), do: old.value

    %{
      id: id,
      status: "running",
      value: value,
      good?: same? and old.good?,
      # whether the value is made of the parts of this run
      parts?: same? and old.parts?,
      error: nil,
      info: info
    }
  end

  defp entry({:done, value}, info, _old, _opts), do: ended("succeeded", value, nil, info)
  defp entry({:error, error}, info, _old, _opts), do: ended("failed", nil, error, info)
  defp entry(nil, info, _old, _opts), do: ended("none", nil, nil, info)

  defp ended(status, value, error, info),
    do: %{
      id: nil,
      status: status,
      value: value,
      good?: false,
      parts?: false,
      error: error,
      info: info
    }

  # the first part takes the place of an older value that was kept
  defp on({:part, part}, entry, opts) do
    add = opts[:part] || (&((&1 || "") <> &2))
    value = add.(if(entry.parts?, do: entry.value), part)
    %{entry | status: "running", value: value, good?: false, parts?: true}
  end

  defp on({:done, result}, entry, opts) do
    value = if f = opts[:value], do: f.(result), else: result
    %{entry | status: "succeeded", value: value, good?: true, error: nil}
  end

  # a result of this very query is on screen: it stays when the query, asked again, fails
  defp on({:failed, _error}, %{good?: true} = entry, _opts), do: %{entry | status: "succeeded"}
  defp on(:cancelled, %{good?: true} = entry, _opts), do: %{entry | status: "succeeded"}
  defp on({:failed, error}, entry, _opts), do: %{entry | status: "failed", error: error}
  defp on(:cancelled, entry, _opts), do: %{entry | status: "cancelled"}
  defp on({:queued, _place}, entry, _opts), do: %{entry | status: "queued"}
  defp on(:running, entry, _opts), do: %{entry | status: "running"}

  # the runs only the old entries waited for are released
  defp replace(socket, name, opts, kept) do
    new = store(socket, name, opts, kept)
    held = for {__MODULE__, other} <- AshLiveVue.parts(new), id <- ids(new, other), do: id
    for id <- ids(socket, name), id not in held, do: runner(opts).release(id)
    new
  end

  defp store(socket, name, opts, kept) do
    entries = Map.new(kept, fn {key, {entry, _ids}} -> {key, seen(entry, opts)} end)
    shown = if f = opts[:show], do: f.(entries), else: entries
    socket |> Kind.keep(name, kept) |> assign(name, shown)
  end

  defp seen(entry, opts),
    do: if(opts[:next], do: entry, else: Map.take(entry, [:status, :value, :error, :info]))

  # each entry with the ids it waits for
  defp held(entries, opts) do
    ids = opts[:ids] || fn %{id: id} -> List.wrap(id) end
    Map.new(entries, fn {key, entry} -> {key, {entry, ids.(entry)}} end)
  end

  defp ids(socket, name),
    do:
      for({_key, {_entry, ids}} <- Kind.kept(socket, name) || %{}, id <- ids, uniq: true, do: id)

  defp entry_of(kept, key), do: with({entry, _ids} <- kept[key], do: entry)

  defp opts(socket, name), do: socket.private.ash_live_vue.screen.__ash_part__(name)

  defp runner(opts), do: opts[:runner] || AshLiveVue.config(:runner)
end
