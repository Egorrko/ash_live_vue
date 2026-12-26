defmodule AshLiveVue.AtOnce.Gate do
  @moduledoc false
  # Runs calls at once so that they do get in each other's way, every time: after each query a call
  # waits until all the others have made theirs too. All have looked before the first one writes.
  #
  # One that waits for a lock in the database will not come: the others go on without it, or the one
  # that has the lock would never let it go. The database is asked who waits, so nothing depends on
  # how fast the computer is.

  alias AshLiveVue.AtOnce.Copy
  alias Ecto.Adapters.SQL

  # a call that is neither in the database nor at the gate works elsewhere: ms to wait for it
  @elsewhere 300

  def open, do: attach({__MODULE__, self()})

  defp attach(id) do
    :ok = :telemetry.attach(id, Copy.event(), &__MODULE__.queried/4, nil)
    id
  end

  def close(id), do: :telemetry.detach(id)

  @doc false
  # in the process of the call
  def queried(_event, _measurements, _metadata, _config) do
    if to = Process.get(__MODULE__) do
      send(to, {__MODULE__, self()})

      receive do
        {__MODULE__, :go} -> :ok
      end
    end
  end

  @doc "What each of `calls` has given, `{:died, why}` for one that has died, or `:timeout`."
  def run(copy, calls, timeout) do
    gate = self()

    tasks =
      for call <- calls, into: %{} do
        task =
          Task.async(fn ->
            Process.put(__MODULE__, gate)
            call.()
          end)

        {task.ref, task.pid}
      end

    now = now()

    wait(%{
      copy: copy,
      tasks: tasks,
      held: [],
      away: [],
      done: [],
      moved: now,
      until: now + timeout
    })
  end

  defp wait(%{tasks: tasks} = s) when map_size(tasks) == 0, do: s.done

  defp wait(s) do
    absent = Map.values(s.tasks) -- s.held

    receive do
      {__MODULE__, pid} ->
        wait(%{s | held: [pid | s.held], away: s.away -- [pid], moved: now()})

      {ref, result} when is_map_key(s.tasks, ref) ->
        Process.demonitor(ref, [:flush])
        wait(ended(s, ref, result))

      {:DOWN, ref, :process, _pid, why} when is_map_key(s.tasks, ref) ->
        wait(ended(s, ref, {:died, why}))
    after
      if(s.held != [] and absent -- s.away == [], do: 0, else: 2) ->
        cond do
          now() > s.until -> stop(s)
          s.held == [] -> wait(s)
          absent -- s.away == [] -> wait(go(s))
          true -> s |> look(absent) |> wait()
        end
    end
  end

  # Those at the gate do not move while this looks, so one that waits for a lock now waits for them,
  # or for another that waits.
  defp look(s, absent) do
    %{rows: [[locked, busy]]} =
      SQL.query!(
        s.copy.pid,
        """
        SELECT count(*) FILTER (WHERE wait_event_type = 'Lock'),
            count(*) FILTER (WHERE state = 'active' AND wait_event_type IS DISTINCT FROM 'Lock')
          FROM pg_stat_activity
          WHERE datname = current_database() AND backend_type = 'client backend'
            AND pid <> pg_backend_pid()
        """,
        []
      )

    cond do
      locked >= length(absent -- s.away) -> go(s)
      busy == 0 and now() - s.moved > @elsewhere -> go(%{s | away: absent})
      true -> s
    end
  end

  defp go(s) do
    for pid <- s.held, do: send(pid, {__MODULE__, :go})
    %{s | held: [], moved: now()}
  end

  defp ended(s, ref, result) do
    {pid, tasks} = Map.pop(s.tasks, ref)
    %{s | tasks: tasks, away: s.away -- [pid], done: [result | s.done], moved: now()}
  end

  defp stop(s) do
    for {ref, pid} <- s.tasks do
      Process.demonitor(ref, [:flush])
      Process.unlink(pid)
      Process.exit(pid, :kill)
    end

    :timeout
  end

  defp now, do: System.monotonic_time(:millisecond)
end
