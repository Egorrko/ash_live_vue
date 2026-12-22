defmodule AshLiveVue.Notifier do
  @moduledoc """
  Tells the open screens that a resource changed: `notifiers: [AshLiveVue.Notifier]`.

  The message names the resource and the ids of the record (its own and those of its
  `belongs_to`), nothing else. Each screen reads the data again under its own person's rights.

  It hears what Ash tells. Not told: `Ash.bulk_*` without `notify?: true`, an action inside
  `Repo.transaction` (take `Ash.transact`), SQL and the cascades of the database.
  """
  use Ash.Notifier

  @impl true
  def notify(%{resource: resource, data: record}) do
    change = {resource, keys(resource, record)}

    # the screen that acts reads its data once, after the act
    case Process.get(__MODULE__) do
      nil -> :ok
      changes -> Process.put(__MODULE__, [change | changes])
    end

    if pubsub = AshLiveVue.config(:pubsub) do
      message = {:ash_live_vue, :changed, change}
      Phoenix.PubSub.broadcast_from(pubsub, self(), topic(resource), message)
    end

    :ok
  end

  @doc "Runs `fun`: `{result, the changes it made}`."
  def watch(fun) do
    Process.put(__MODULE__, [])
    result = fun.()
    {result, Process.get(__MODULE__)}
  after
    Process.delete(__MODULE__)
  end

  @doc false
  def subscribe(resource) do
    if __MODULE__ not in Ash.Resource.Info.notifiers(resource),
      do:
        raise(
          ArgumentError,
          "add #{inspect(__MODULE__)} to the notifiers of #{inspect(resource)}"
        )

    if pubsub = AshLiveVue.config(:pubsub), do: Phoenix.PubSub.subscribe(pubsub, topic(resource))
  end

  defp topic(resource), do: "ash_live_vue:#{inspect(resource)}"

  defp keys(resource, record) do
    parents =
      for %{type: :belongs_to} = r <- Ash.Resource.Info.relationships(resource),
          do: r.source_attribute

    Map.take(record, Ash.Resource.Info.primary_key(resource) ++ parents)
  end
end
