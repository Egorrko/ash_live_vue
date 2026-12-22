defmodule AshLiveVue.Test do
  @moduledoc """
  Calls an act of an open screen as its page does.

      assert %{ok: true, data: %{"id" => id}} = act(view, :create_team, %{name: "Sales"})
  """
  import ExUnit.Assertions
  import Phoenix.LiveViewTest

  @doc "The answer of the act; the keys of `input` are those of the page (`teamId`)."
  def act(view, name, input \\ %{}, extra \\ %{}) do
    push(view, Map.merge(%{"act" => to_string(name), "input" => input, "id" => "test"}, extra))
  end

  @doc "Sets the state of the screen as the page does."
  def set(view, state), do: push(view, %{"set" => state})

  @doc "An act that the page repeats until it is answered; call it again with the same `id`."
  def once(view, who, id, name, input, left \\ 60_000),
    do: act(view, name, input, %{"once" => %{"id" => id, "left" => left, "who" => who}})

  defp push(view, payload) do
    # as over the wire: string keys, no atoms among the values
    payload = payload |> Jason.encode!() |> Jason.decode!()
    render_hook(view, "ash", payload)
    assert_reply(view, reply)
    reply
  end
end
