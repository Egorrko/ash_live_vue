defmodule AshLiveVue.Deaths do
  @moduledoc false
  # What a screen opened by a test died of. It may be dead before the test gets to watch it, and then
  # only "no process" is left of the reason: so a process of its own watches it from its mount on.
  use GenServer

  @mount [:phoenix, :live_view, :mount, :start]
  @wait 5_000

  @doc "Calls `fun` with what `of/2` asks."
  def watched(fun) do
    {:ok, deaths} = GenServer.start(__MODULE__, self())
    :ok = :telemetry.attach({__MODULE__, deaths}, @mount, &__MODULE__.mounted/4, deaths)

    try do
      fun.(deaths)
    after
      :telemetry.detach({__MODULE__, deaths})
      GenServer.stop(deaths)
    end
  end

  @doc "What the screen has died of, or dies of soon; `{:ok, reason}` or `:error`."
  def of(deaths, pid) do
    GenServer.call(deaths, {:of, pid}, @wait)
  catch
    :exit, _ -> :error
  end

  # in the process of the screen, which goes on when it is watched
  def mounted(_event, _numbers, %{socket: %{transport_pid: page}}, deaths) when is_pid(page) do
    GenServer.call(deaths, :watch, @wait)
  catch
    # the test is over
    :exit, _ -> :ok
  end

  def mounted(_event, _numbers, _meta, _deaths), do: :ok

  @impl true
  def init(test) do
    {:ok, %{test: Process.monitor(test), died: %{}, asked: %{}}}
  end

  @impl true
  def handle_call(:watch, {pid, _tag}, state) do
    Process.monitor(pid)
    {:reply, :ok, state}
  end

  def handle_call({:of, pid}, from, state) do
    case state.died do
      %{^pid => why} -> {:reply, {:ok, why}, state}
      _ -> {:noreply, put_in(state.asked[pid], from)}
    end
  end

  @impl true
  def handle_info({:DOWN, test, :process, _pid, _why}, %{test: test} = state),
    do: {:stop, :normal, state}

  def handle_info({:DOWN, _ref, :process, pid, why}, state) do
    {from, asked} = Map.pop(state.asked, pid)
    if from, do: GenServer.reply(from, {:ok, why})
    {:noreply, %{state | asked: asked, died: Map.put(state.died, pid, why)}}
  end
end
