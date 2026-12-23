defmodule AshLiveVue.OutageTest do
  @moduledoc "Which errors pass by themselves, and who may read at once."
  use ExUnit.Case, async: true

  alias Ash.Error.{Forbidden, Invalid, Unknown}
  alias AshLiveVue.{Outage, Slots}

  defp postgres(code, name),
    do: %Postgrex.Error{postgres: %{code: name, pg_code: code, severity: "ERROR", message: "x"}}

  test "the connection, a timeout, a full server: bare, and as Ash wraps them" do
    for error <- [
          DBConnection.ConnectionError.exception("tcp connect: refused"),
          postgres("57P01", :admin_shutdown),
          postgres("57014", :query_canceled),
          postgres("53300", :too_many_connections),
          postgres("40P01", :deadlock_detected)
        ] do
      assert Outage.outage?(error)
      assert Outage.outage?(Ash.Error.to_error_class(error))
    end

    assert Outage.outage?(Invalid.exception(errors: [Invalid.Timeout.exception(timeout: 5)]))
    assert Outage.outage?({:timeout, {GenServer, :call, [self(), :x, 5_000]}})
    # a task dies with the error and where it was raised
    assert Outage.outage?({DBConnection.ConnectionError.exception("closed"), []})
  end

  test "a refusal, a mistake and a part of an outage are none" do
    refused = Forbidden.exception(errors: [])
    away = DBConnection.ConnectionError.exception("closed")

    for error <- [
          refused,
          Unknown.exception(errors: []),
          Ash.Error.to_error_class([away, Forbidden.Policy.exception([])]),
          Ash.Error.to_error_class(postgres("42703", :undefined_column)),
          Ash.Error.to_error_class("the text ** (DBConnection.ConnectionError) in the middle"),
          ArgumentError.exception("no"),
          {:badmatch, 1},
          :nothing
        ] do
      refute Outage.outage?(error)
    end

    assert Outage.forbidden?(refused)
    assert Outage.forbidden?({refused, []})
    refute Outage.forbidden?(away)
  end

  test "a slot is taken once, given back once, and not lost with its process" do
    slots = Slots.new(2)
    one = Slots.take(slots, 60_000)
    assert one
    # the holder is killed before it gives the slot back
    assert Slots.take(slots, 50)
    refute Slots.take(slots, 60_000)
    Process.sleep(60)
    late = Slots.take(slots, 60_000)
    assert late
    refute Slots.take(slots, 60_000)

    Slots.give(one)
    Slots.give(one)
    assert Slots.take(slots, 60_000)
    refute Slots.take(slots, 60_000)
  end

  test "many at once never hold more than there are" do
    slots = Slots.new(3)
    held = :counters.new(1, [])

    1..200
    |> Task.async_stream(
      fn _ ->
        if slot = Slots.take(slots, 60_000) do
          :counters.add(held, 1, 1)
          assert :counters.get(held, 1) <= 3
          Process.sleep(1)
          :counters.sub(held, 1, 1)
          Slots.give(slot)
        end
      end,
      max_concurrency: 50
    )
    |> Stream.run()
  end
end
