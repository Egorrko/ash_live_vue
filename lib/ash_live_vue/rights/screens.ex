defmodule AshLiveVue.Rights.Screens do
  @moduledoc false
  # The screens of an application against the tables of rights it keeps: `AshLiveVue.Rights.every_screen!/1`.

  alias AshLiveVue.{Act, Mistake}

  @table ~r/\A# Who [^\n]*\(AshLiveVue\.Rights\)/

  def problems(opts) do
    app = opts[:app] || Mix.Project.config()[:app]

    files =
      for f <- Path.wildcard(opts[:files]),
          File.regular?(f),
          text = File.read!(f),
          text =~ @table,
          do: {f, text}

    named =
      for {_file, text} <- files, line <- String.split(text, "\n"), into: MapSet.new(), do: line

    screens = screens(app)
    except = opts[:except]
    left_out = for {screen, _why} <- except, do: screen
    missing = for s <- screens, inspect(s) not in named and s not in left_out, do: s

    if(missing == [], do: [], else: [missing(missing, files, opts[:files])]) ++
      Enum.flat_map(except, &exception(&1, screens, named, app))
  end

  @doc "The modules of the application with `use AshLiveVue`."
  def screens(app) do
    Application.load(app)

    for module <- Application.spec(app, :modules) || [],
        Code.ensure_loaded?(module) and function_exported?(module, :__ash_screen__, 0),
        do: module
  end

  defp missing(screens, files, looked) do
    where =
      if files == [],
        do: "there is no table in #{looked}",
        else: "looked in #{Enum.map_join(files, ", ", &elem(&1, 0))}"

    """
    nobody has said who may see and do what on these screens (#{where}):

    #{Enum.map_join(screens, "\n", &"      #{inspect(&1)}")}

    Give each its lines in acts: of AshLiveVue.Rights.check!, with an example for each act, then
    RIGHTS=update mix test, and read the table:

          acts: %{
    #{Enum.map_join(screens, ",\n", &"        #{inspect(&1)} => [#{acts(&1)}]")}
          }

    Or, where every person sees and does the same, say why it needs none:

          AshLiveVue.Rights.every_screen!(except: [{#{inspect(hd(screens))}, "..."}])
    """
  end

  defp acts(screen) do
    Enum.map_join(screen.__ash_screen__().acts, ", ", fn name ->
      act = screen.__ash_act__(to_string(name))
      ids = if Act.record?(act), do: ["id"], else: []
      keys = ids ++ Enum.map(Act.inputs(act), &Act.camel(&1.name))
      "#{name}: %{#{Enum.map_join(keys, ", ", &"#{&1}: ...")}}"
    end)
  end

  defp exception({screen, why}, screens, named, app) do
    cond do
      screen not in screens ->
        [
          "except: names #{inspect(screen)}, which is no screen of #{inspect(app)}" <>
            near(screen, screens)
        ]

      inspect(screen) in named ->
        [
          "except: names #{inspect(screen)}, which is in a table of rights: take it out of except:"
        ]

      not is_binary(why) or String.trim(why) == "" ->
        [
          "except: gives no reason for #{inspect(screen)}: {#{inspect(screen)}, \"why it needs no table\"}"
        ]

      true ->
        []
    end
  end

  defp near(screen, screens),
    do: if(near = Mistake.near(screen, screens), do: ": #{near}", else: ": take it out")
end
