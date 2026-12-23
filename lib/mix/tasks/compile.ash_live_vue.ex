defmodule Mix.Tasks.Compile.AshLiveVue do
  @shortdoc "Writes the typed clients of the screens that use AshLiveVue"
  @moduledoc """
  Runs after `:elixir`, because it reads the compiled screens:

      compilers: Mix.compilers() ++ [:ash_live_vue],
      ash_live_vue: [out: "assets/lib/screens"]
  """
  use Mix.Task.Compiler

  alias AshLiveVue.Mistake

  @impl true
  def run(_args) do
    config = Mix.Project.config()
    ebin = Mix.Project.compile_path(config)
    out = config[:ash_live_vue][:out] || "assets/js/screens"
    stamp = Path.join(Mix.Project.manifest_path(config), "compile.ash_live_vue")

    if File.read(stamp) == {:ok, state(ebin, out)} do
      {:noop, []}
    else
      problems = ebin |> screens() |> AshLiveVue.Gen.write(out)
      if problems == [], do: File.write!(stamp, state(ebin, out)), else: File.rm(stamp)
      if problems == [], do: contract(config)

      for {_module, mistake} <- problems,
          do: Mix.shell().error("error: #{Mistake.show(mistake)}\n")

      if problems != [], do: Mix.shell().error(summary(problems))
      diagnostics = Enum.map(problems, &diagnostic/1)

      {if(problems == [], do: :ok, else: :error), diagnostics}
    end
  end

  defp summary(problems) do
    screens = for {module, _} <- problems, uniq: true, do: inspect(module)
    "ash_live_vue: #{length(problems)} mistake(s) in #{Enum.join(screens, ", ")}"
  end

  defp diagnostic({module, mistake}) do
    file =
      case mistake.at do
        {file, _line} -> Path.absname(file)
        nil -> to_string(module.module_info(:compile)[:source])
      end

    %Mix.Task.Compiler.Diagnostic{
      compiler_name: "ash_live_vue",
      file: file,
      position: Mistake.position(mistake),
      severity: :error,
      message: Mistake.show(mistake)
    }
  end

  # live_vue_contract ran before the clients were written: their types are read again
  # (`AshLiveVue.Contract`); it does nothing when none of them changed
  defp contract(config) do
    if :live_vue_contract in (config[:compilers] || []),
      do: Mix.Task.rerun("compile.live_vue_contract")
  end

  defp screens(ebin) do
    for path <- Path.wildcard(Path.join(ebin, "Elixir.*.beam")),
        screen?(path),
        module = path |> Path.basename(".beam") |> String.to_atom(),
        Code.ensure_loaded?(module) and function_exported?(module, :__ash_screen__, 0),
        do: module
  end

  defp screen?(path) do
    case :beam_lib.chunks(String.to_charlist(path), [:exports]) do
      {:ok, {_module, [exports: exports]}} -> {:__ash_screen__, 0} in exports
      _ -> false
    end
  end

  # a resource or a type may be in any module: any recompiled one is a reason to look again
  defp state(ebin, out) do
    own = :ash_live_vue |> Application.app_dir() |> Path.join("{ebin,priv}/*") |> Path.wildcard()
    files = Path.wildcard(Path.join(ebin, "*.beam")) ++ Path.wildcard(Path.join(out, "*")) ++ own

    for(f <- files, %{mtime: t, size: s} = File.stat!(f, time: :posix), do: {f, t, s})
    |> then(&:erlang.md5(:erlang.term_to_binary(&1)))
    |> Base.encode16()
  end
end
