defmodule AshLiveVue.Notifier do
  @moduledoc """
  Tells the open screens that a resource changed: `notifiers: [AshLiveVue.Notifier]`.

  The message names the resource and the ids of the record (its own and those of its
  `belongs_to`), nothing else. Each screen reads the data again under its own person's rights.
  A record that goes to another owner is told twice, with the ids before and after; where Ash does
  not know those before (one `UPDATE` of many, a record read without them), all screens of the
  resource are told.

  It hears what Ash tells. Not told: `Ash.bulk_*` without `notify?: true`, an action inside
  `Repo.transaction` (take `Ash.transact`), SQL and the cascades of the database: say it with
  `AshLiveVue.changed/2`.
  """
  use Ash.Notifier

  @untold {__MODULE__, :untold}

  @impl true
  def notify(%{resource: resource, data: record} = notification) do
    changes = [{resource, Map.take(record, keys(resource))} | before(notification)]

    # the screen that acts reads its data once, after the act
    case Process.get(__MODULE__) do
      nil -> :ok
      earlier -> Process.put(__MODULE__, changes ++ earlier)
    end

    Enum.each(changes, &tell(resource, &1))
  end

  defp tell(resource, change) do
    if pubsub = AshLiveVue.config(:pubsub) do
      message = {:ash_live_vue, :changed, change}
      Phoenix.PubSub.broadcast_from(pubsub, self(), topic(resource), message)
    end

    :ok
  end

  @doc false
  def changed(resource, ids) do
    told = keys(resource)

    for {name, _} <- ids, name not in told do
      raise ArgumentError,
            "a change of #{inspect(resource)} does not tell #{inspect(name)}, only #{Enum.map_join(told, ", ", &inspect/1)}"
    end

    change = if ids == [], do: resource, else: {resource, Map.new(ids)}

    # in an act it is told after the act: its transaction is over then
    case Process.get(__MODULE__) do
      nil ->
        tell(resource, change)

      earlier ->
        Process.put(__MODULE__, [change | earlier])
        Process.put(@untold, [{resource, change} | Process.get(@untold, [])])
        :ok
    end
  end

  @doc "Runs `fun`: `{result, the changes it made}`."
  def watch(fun) do
    Process.put(__MODULE__, [])
    result = fun.()
    for {resource, change} <- Process.get(@untold, []), do: tell(resource, change)
    {result, Process.get(__MODULE__)}
  after
    Process.delete(__MODULE__)
    Process.delete(@untold)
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

  # whose it was before the change
  defp before(%{changeset: %Ash.Changeset{action_type: :update} = changeset} = notification) do
    %{resource: resource, data: record} = notification
    keys = keys(resource)
    known = changeset.data |> Map.take(keys) |> Map.reject(fn {_key, id} -> unread?(id) end)
    set = Map.keys(changeset.attributes) ++ Keyword.keys(changeset.atomics)

    cond do
      Enum.any?(keys, &(not is_map_key(known, &1) and &1 in set)) ->
        [resource]

      Enum.any?(known, fn {key, id} -> Map.get(record, key) != id end) ->
        [{resource, record |> Map.take(keys) |> Map.merge(known)}]

      true ->
        []
    end
  end

  defp before(_notification), do: []

  defp unread?(id), do: is_struct(id, Ash.NotLoaded) or is_struct(id, Ash.ForbiddenField)

  @doc "The names of the ids that a message has: what `on: [{Resource, name: ...}]` may ask for."
  def keys(resource) do
    parents =
      for %{type: :belongs_to} = r <- Ash.Resource.Info.relationships(resource),
          do: r.source_attribute

    Enum.uniq(Ash.Resource.Info.primary_key(resource) ++ parents)
  end
end
