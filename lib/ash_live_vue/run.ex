defmodule AshLiveVue.Run do
  @moduledoc """
  Long queries whose results come later as messages (`run` of `AshLiveVue`).

  How the application runs a query is its own: `config :ash_live_vue, runner: MyApp.Runs`, or
  `:runner` of one `run`, a module of this behaviour.

  Two entries, also of two `run`s, may wait for one id: each hears it, and it is released when
  neither needs it. Closing the screen releases nothing: the runner has to watch its subscribers.
  """
  @behaviour AshLiveVue.Kind

  import Phoenix.Component, only: [assign: 3]

  alias AshLiveVue.Kind

  @type event ::
          :running | {:queued, integer()} | {:done, term()} | {:failed, term()} | :cancelled

  @doc "A message of the runner as the id of the run and what happened; nil for any other message."
  @callback event(message :: term()) :: {id :: term(), event()} | nil

  @doc "The screen no longer waits for the run."
  @callback release(id :: term()) :: term()

  @impl Kind
  def init(name, opts, socket), do: put(socket, name, opts, %{})

  @impl Kind
  def read(name, opts, keys, socket) do
    if Phoenix.LiveView.connected?(socket) do
      old = Kind.kept(socket, name)
      started = opts[:start].(socket.assigns, keys)
      fresh = Map.new(started, fn {key, run, info} -> {key, entry(run, info, old[key], opts)} end)
      rest = if keys == :all, do: %{}, else: Map.drop(old, keys)
      new = put(socket, name, opts, Map.merge(rest, fresh))
      held = ids(new)

      for id <- ids(old), id not in held, do: runner(opts).release(id)
      new
    else
      socket
    end
  end

  @impl Kind
  def info(name, opts, message, socket) do
    entries = Kind.kept(socket, name)

    with {id, event} <- runner(opts).event(message),
         [_ | _] = waiting <- for({key, %{id: ^id}} <- entries, do: key) do
      entries =
        Enum.reduce(waiting, entries, &Map.update!(&2, &1, fn e -> on(event, e, opts) end))

      {:ok, put(socket, name, opts, entries)}
    else
      _ -> :other
    end
  end

  # the value on screen stays while its own query is asked again; with `keep: true` also
  # while another query takes its place
  defp entry({:ok, id}, info, old, opts) do
    same? = old != nil and old.id == id
    value = if old && (same? or opts[:keep]), do: old.value
    %{id: id, status: "running", value: value, good?: same? and old.good?, error: nil, info: info}
  end

  defp entry({:done, value}, info, _old, _opts), do: ended("succeeded", value, nil, info)
  defp entry({:error, error}, info, _old, _opts), do: ended("failed", nil, error, info)
  defp entry(nil, info, _old, _opts), do: ended("none", nil, nil, info)

  defp ended(status, value, error, info),
    do: %{id: nil, status: status, value: value, good?: false, error: error, info: info}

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

  defp put(socket, name, opts, entries) do
    seen =
      Map.new(entries, fn {key, e} -> {key, Map.take(e, [:status, :value, :error, :info])} end)

    shown = if f = opts[:show], do: f.(seen), else: seen
    socket |> Kind.keep(name, entries) |> assign(name, shown)
  end

  # the ids of every `run` of the screen, or of the entries of one
  defp ids(%Phoenix.LiveView.Socket{} = socket) do
    for {__MODULE__, name} <- AshLiveVue.parts(socket),
        id <- ids(Kind.kept(socket, name) || %{}),
        do: id
  end

  defp ids(entries), do: for({_key, %{id: id}} when id != nil <- entries, uniq: true, do: id)

  defp runner(opts), do: opts[:runner] || AshLiveVue.config(:runner)
end
