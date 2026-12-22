defmodule AshLiveVue.Contract do
  @moduledoc """
  Checks what goes between a screen and its page against the types of the generated client.

  A type given as `{:ts, "Row[]", "@/lib/rows"}` is written by hand on the page's side, and
  `:show` builds the value on the server's: nothing compares them. With
  [live_vue_contract](https://hex.pm/packages/live_vue_contract) in the application, name the
  generated clients in its config, and in tests and development a difference raises:

      config :live_vue_contract, types: ["assets/lib/screens/*-live.ts"]

  Checked are the answers of the acts, the options of an `ask` and the state a page sets, those
  that the screen has let through. Without that package or its config, and in a release, nothing is.
  """
  @compile {:no_warn_undefined, LiveVueContract.Types}

  alias AshLiveVue.Act
  alias AshLiveVue.Gen

  @doc false
  def answer!(screen, act, %{ok: true, data: data}) do
    check!(screen, "Acts", [to_string(act), "data"], data, "the answer of act #{inspect(act)}")
  end

  def answer!(_screen, _act, _reply), do: :ok

  @doc false
  def ask!(screen, run, options) do
    if screen.__ash_part__(run)[:ask_type],
      do: check!(screen, "Asks", [to_string(run)], options, "the ask of run #{inspect(run)}"),
      else: :ok
  end

  @doc false
  def state!(screen, values) do
    for {name, value} <- values,
        do: check!(screen, "State", [Act.camel(name)], value, "the state #{inspect(name)}")

    :ok
  end

  defp check!(screen, part, at, value, what) do
    if Code.ensure_loaded?(LiveVueContract.Types) do
      LiveVueContract.Types.check!(
        Gen.screen_name(screen) <> part,
        value,
        "#{what} of #{inspect(screen)}",
        at: at
      )
    else
      :ok
    end
  end
end
