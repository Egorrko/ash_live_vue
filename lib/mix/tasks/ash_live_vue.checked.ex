defmodule Mix.Tasks.AshLiveVue.Checked do
  @shortdoc "Names the screens that no test has put through Rights, AtOnce and Fuzz"
  @moduledoc """
  After all tests: fails when a screen (a module with `use AshLiveVue`) has passed no
  `AshLiveVue.Rights.check!`, and, where it has something to press, no `AshLiveVue.AtOnce.check!` or
  no `AshLiveVue.Fuzz.check!`.

      rm -rf _build/ash_live_vue_checked && mix test && MIX_ENV=test mix ash_live_vue.checked

  Each check that passes leaves a mark in `_build/ash_live_vue_checked`, so this is for a run of all
  tests, in one part or in several. An act left out with `except:` of a check is not looked for.

  A screen that needs no check, with the reason, in `config/test.exs`:

      config :ash_live_vue,
        unchecked: [{MyAppWeb.AboutLive, [:rights], "a text, the same for everybody"}]

  The checks are `:rights`, `:at_once` and `:fuzz`. An exception for a screen that is checked after all, or
  is no longer there, fails too.
  """
  use Mix.Task

  @impl true
  def run(_args) do
    Mix.Task.run("app.config")
    except = Application.get_env(:ash_live_vue, :unchecked, [])

    case AshLiveVue.Checked.problems(Mix.Project.config()[:app], except) do
      {[], count} -> Mix.shell().info("#{count} screens: rights, at once and fuzz are checked")
      {problems, _count} -> Mix.raise(Enum.join(problems, "\n\n"))
    end
  end
end
