defmodule AshLiveVue.Fuzz.Log do
  @moduledoc false
  # The errors that the screens of one test have logged. A handler runs in the process that logs, so
  # it knows whose error it is: other tests may log at the same time.

  def start do
    if Logger.compare_levels(Logger.level(), :error) == :gt,
      do: raise(ArgumentError, "the errors of the screen are not logged: config :logger, level:")

    id = :"ash_live_vue_fuzz_#{System.unique_integer([:positive])}"
    :ok = :logger.add_handler(id, __MODULE__, %{level: :error, config: %{to: self()}})
    id
  end

  def stop(id) do
    :logger.remove_handler(id)
    take()
    :ok
  end

  @doc "The first error since the last call, of the screen or of a task it started."
  def of(pid) do
    Enum.find_value(take(), fn {pids, text} -> if pid in pids, do: text end)
  end

  defp take do
    receive do
      {__MODULE__, pids, text} -> [{pids, text} | take()]
    after
      0 -> []
    end
  end

  # called by `:logger`
  def log(event, %{config: %{to: to}}) do
    pids = [self() | Process.get(:"$callers", [])]
    if to in pids, do: send(to, {__MODULE__, pids, text(event)})
  end

  defp text(%{msg: {:string, text}}), do: IO.chardata_to_string(text)

  defp text(%{meta: %{crash_reason: {reason, stack}}}) when is_list(stack),
    do: Exception.format(if(is_exception(reason), do: :error, else: :exit), reason, stack)

  defp text(%{msg: {:report, report}}), do: inspect(report, limit: 20)
  defp text(%{msg: {format, args}}), do: format |> :io_lib.format(args) |> IO.chardata_to_string()
end
