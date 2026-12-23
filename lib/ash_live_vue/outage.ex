defmodule AshLiveVue.Outage do
  @moduledoc """
  Whether a failed reading passes by itself: the database is away, does not keep up, or gave up on
  the query. An open screen keeps its data then and reads again. Everything else, a refusal and a
  mistake in the code among them, stays what it is.
  """

  require Logger

  alias AshLiveVue.Slots

  @first_pause 1_000
  @last_pause 10_000
  @quiet 60_000

  # Ash keeps the error of a database as its text. The codes are the classes of PostgreSQL:
  # connection, rollback of a deadlock, resources, an operator (a timeout among them), a lock.
  @text ~r/\A\*\* \((DBConnection\.ConnectionError\)|RuntimeError\) could not lookup Ecto repo|Postgrex\.Error\) \w+ (08|40|53|57|55P03))/

  @doc "Of an error, of one that Ash wrapped, and of the reason of an exit."
  def outage?(%Ash.Error.Invalid.Timeout{}), do: true

  def outage?(%Ash.Error.Unknown.UnknownError{error: text}) when is_binary(text),
    do: text =~ @text

  def outage?(%Ash.Error.Unknown.UnknownError{error: error}), do: outage?(error)

  def outage?(%{errors: [_ | _] = errors} = error) when is_exception(error),
    do: Enum.all?(errors, &outage?/1)

  def outage?(error) when is_exception(error), do: Exception.format_banner(:error, error) =~ @text
  def outage?({:timeout, {_module, _function, _args}}), do: true
  def outage?({:noproc, {DBConnection.Holder, _function, _args}}), do: true
  def outage?({reason, {_module, _function, _args}}), do: outage?(reason)
  def outage?({error, stack}) when is_list(stack), do: outage?(error)
  def outage?(_error), do: false

  @doc "Whether the person may not read it: also a part of the error decides."
  def forbidden?(%{class: :forbidden}), do: true
  def forbidden?(%{errors: errors}) when is_list(errors), do: Enum.any?(errors, &forbidden?/1)
  def forbidden?({error, stack}) when is_list(stack), do: forbidden?(error)
  def forbidden?(_error), do: false

  @doc "How long to wait after so many failures in a row: twice as long each time, no two screens alike."
  def pause(failures) do
    longest = min(@first_pause * 2 ** min(failures - 1, 10), @last_pause)
    div(longest, 2) + :rand.uniform(div(longest, 2))
  end

  @doc "Says it in the log once a minute, however many screens it happens to."
  def tell(screen, name, error) do
    if Slots.take(told(), @quiet) do
      Logger.error(
        "data #{inspect(name)} of #{inspect(screen)} could not be read again: #{reason(error)}\n" <>
          "The open screens keep what they show and read again by themselves. " <>
          "This is said once a minute for all of them."
      )
    end

    :ok
  end

  @doc false
  def forget, do: :atomics.put(told(), 1, System.monotonic_time())

  defp told, do: Slots.shared(:told, 1)

  defp reason(error) when is_exception(error), do: Exception.message(error)
  defp reason(reason), do: Exception.format_exit(reason)
end
