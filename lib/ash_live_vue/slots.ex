defmodule AshLiveVue.Slots do
  @moduledoc """
  How many screens of a node read again at once, so that the acts of people get a connection too.

  An array of atomics, one number for a slot: until when it is taken. No process holds a queue: a
  screen that finds no slot free goes on with its messages and tries later. A holder that was
  killed gives nothing back, its slot is free again when its time is over.

  The last number is how long the latest holder had waited, in ms: the longer the wait on the node,
  the rarer each screen tries. The same pause for all, or those who wait longest would come last.
  """

  @doc "An array of `count` free slots."
  def new(count) do
    slots = :atomics.new(count + 1, signed: true)
    for i <- 1..count, do: :atomics.put(slots, i, now())
    slots
  end

  @doc "The array of the node for `name`, made at the first call."
  def shared(name, count) do
    key = {__MODULE__, name, count}

    with nil <- :persistent_term.get(key, nil),
         do: :global.trans({key, self()}, fn -> first(key, count) end, [node()])
  end

  # two that come first at the same time get the same array
  defp first(key, count) do
    with nil <- :persistent_term.get(key, nil) do
      slots = new(count)
      :persistent_term.put(key, slots)
      slots
    end
  end

  @doc "The slots for reading: `config :ash_live_vue, reads:`, or half of the pool of the repo."
  def reads, do: shared(:reads, AshLiveVue.config(:reads) || half_of_pool())

  defp half_of_pool do
    with nil <- :persistent_term.get({__MODULE__, :half}, nil) do
      config = if repo = AshLiveVue.config(:repo), do: repo.config(), else: []
      half = max(div((config[:pool_size] || 10) * (config[:pool_count] || 1), 2), 1)
      :persistent_term.put({__MODULE__, :half}, half)
      half
    end
  end

  @doc "A free slot, taken for at most `ms`; nil: all are taken."
  def take(slots, ms) do
    now = now()
    until = now + System.convert_time_unit(ms, :millisecond, :native)
    count = :atomics.info(slots).size - 1
    first = :rand.uniform(count)

    Enum.find_value(1..count, fn i ->
      i = rem(first + i, count) + 1
      taken = :atomics.get(slots, i)

      if taken <= now and :atomics.compare_exchange(slots, i, taken, until) == :ok,
        do: {slots, i, until}
    end)
  end

  @doc "Gives a slot back; one that another has taken since stays with them."
  def give({slots, i, until}) do
    :atomics.compare_exchange(slots, i, until, now())
    :ok
  end

  @doc "Tells how long the one who took a slot had waited."
  def waited(slots, ms), do: :atomics.put(slots, :atomics.info(slots).size, ms)

  @doc "In how many ms to try again, at random: no order is kept."
  def pause(slots) do
    waited = :atomics.get(slots, :atomics.info(slots).size)
    5 + :rand.uniform(waited |> div(4) |> max(20) |> min(400))
  end

  defp now, do: System.monotonic_time()
end
