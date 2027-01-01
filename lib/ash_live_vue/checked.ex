defmodule AshLiveVue.Checked do
  @moduledoc false
  # Which screens the tests have put through which check: each check that has passed leaves a mark, and
  # `mix ash_live_vue.checked` names the screens without one. A mark and not a look at the files of the
  # tests: a call through a helper of the application counts, a call that never ran does not.

  alias AshLiveVue.Mistake
  alias AshLiveVue.Rights.Screens

  @checks [
    rights: {"AshLiveVue.Rights.check!", "who sees and does what"},
    at_once: {"AshLiveVue.AtOnce.check!", "two people at once"},
    fuzz: {"AshLiveVue.Fuzz.check!", "anything that a page may send"}
  ]

  @doc "Where the marks are, for all parts of a partitioned run."
  def folder, do: Path.join(Path.dirname(Mix.Project.build_path()), "ash_live_vue_checked")

  @doc "Called by a check that has passed."
  def mark(check, screen) do
    # the tests of a release have no Mix, and nobody asks there
    if Code.ensure_loaded?(Mix.Project) and Mix.Project.get() do
      File.mkdir_p!(folder())
      File.write!(Path.join(folder(), name(check, screen)), "")
    end

    :ok
  end

  defp name(check, screen), do: "#{check} #{inspect(screen)}"

  @doc "`{what is wrong, how many screens}`, by `except`: `[{screen, [check], why}]`."
  def problems(app, except, folder \\ folder()) do
    screens = Screens.screens(app)
    marks = with {:error, _} <- File.ls(folder), do: {:ok, []}
    marks = elem(marks, 1)

    left_out = for {screen, checks, _why} <- except, check <- checks, do: {screen, check}

    missing =
      for screen <- screens,
          checks =
            for(
              c <- needed(screen),
              name(c, screen) not in marks,
              {screen, c} not in left_out,
              do: c
            ),
          checks != [],
          do: {screen, checks}

    {Enum.map(except, &exception(&1, screens, marks))
     |> Enum.reject(&is_nil/1)
     |> Kernel.++(if(missing == [], do: [], else: [missing(missing)])), length(screens)}
  end

  # a screen with nothing to press has its rights alone
  defp needed(screen) do
    %{acts: acts, state: state, parts: parts} = screen.__ash_screen__()

    [:rights] ++
      if(acts != [], do: [:at_once], else: []) ++
      if acts ++ state ++ parts != [], do: [:fuzz], else: []
  end

  defp exception({screen, checks, why}, screens, marks) do
    unknown = checks -- Keyword.keys(@checks)

    cond do
      screen not in screens ->
        "unchecked: names #{inspect(screen)}, which is no screen here" <>
          if(near = Mistake.near(screen, screens), do: ": #{near}", else: ": take it out")

      unknown != [] ->
        "unchecked: of #{inspect(screen)} names #{inspect(hd(unknown))}, there are :rights, :at_once and :fuzz"

      not is_binary(why) or String.trim(why) == "" ->
        "unchecked: gives no reason for #{inspect(screen)}"

      check = Enum.find(checks, &(name(&1, screen) in marks)) ->
        "unchecked: names #{inspect(check)} of #{inspect(screen)}, and a test does check it: take it out"

      true ->
        nil
    end
  end

  defp missing(missing) do
    {screen, checks} = hd(missing)

    """
    screens that no test has put through these checks:

    #{Enum.map_join(missing, "\n", fn {screen, checks} -> "      #{inspect(screen)}: " <> Enum.map_join(checks, ", ", &elem(@checks[&1], 0)) end)}

    Each is a few lines of a test, see its module:

    #{for {check, {call, what}} <- @checks, Enum.any?(missing, &(check in elem(&1, 1))), do: "      #{call}  #{what}\n"}
    Or say in config/test.exs why a screen needs none:

          config :ash_live_vue, unchecked: [{#{inspect(screen)}, #{inspect(checks)}, "..."}]
    """
  end
end
