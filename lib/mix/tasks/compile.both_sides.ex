defmodule Mix.Tasks.Compile.BothSides do
  @shortdoc "Writes the functions marked @browser true for TypeScript"
  @moduledoc """
  Runs after `:elixir`, because it reads the compiled modules:

      compilers: Mix.compilers() ++ [:both_sides],
      both_sides: [out: "assets/js/both_sides"]
  """
  use Mix.Task.Compiler

  @impl true
  def run(_args) do
    config = Mix.Project.config()
    ebin = Mix.Project.compile_path(config)
    out = config[:both_sides][:out] || "assets/js/both_sides"
    stamp = Path.join(Mix.Project.manifest_path(config), "compile.both_sides")
    now = state(ebin, out)

    if File.read(stamp) == {:ok, now} do
      {:noop, []}
    else
      problems = ebin |> BothSides.Gen.modules() |> BothSides.Gen.write(out, config[:app])
      if problems == [], do: File.write!(stamp, state(ebin, out)), else: File.rm(stamp)
      diagnostics = Enum.map(problems, &diagnostic/1)

      for d <- diagnostics, do: Mix.shell().error("error: #{d.message}\n")

      {if(problems == [], do: :ok, else: :error), diagnostics}
    end
  end

  # any module may be reached by a shared function, so any recompiled one is a reason to look again
  defp state(ebin, out) do
    files =
      Path.wildcard(Path.join(ebin, "*.beam")) ++ Path.wildcard(Path.join(out, "**/*.{js,ts}"))

    own = :ash_live_vue |> Application.app_dir("ebin") |> Path.join("*.beam") |> Path.wildcard()

    for(f <- files ++ own, %{mtime: t, size: s} = File.stat!(f, time: :posix), do: {f, t, s})
    |> then(&:erlang.md5(:erlang.term_to_binary(&1)))
    |> Base.encode16()
  end

  defp diagnostic({_module, mistake}) do
    {file, _line} = mistake.at

    %Mix.Task.Compiler.Diagnostic{
      compiler_name: "both_sides",
      file: Path.absname(file),
      position: AshLiveVue.Mistake.position(mistake),
      severity: :error,
      message: AshLiveVue.Mistake.show(mistake)
    }
  end
end
