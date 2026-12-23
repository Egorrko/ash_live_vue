defmodule Mix.Tasks.Compile.AshLiveVue do
  @shortdoc "Writes the typed clients of the screens that use AshLiveVue"
  @moduledoc """
  Runs after `:elixir`, because it reads the compiled screens:

      compilers: Mix.compilers() ++ [:ash_live_vue],
      ash_live_vue: [out: "assets/lib/screens"]

  ## Types of documents

  An embedded resource or a union that an act takes or answers is declared in `types.ts` beside the
  clients, once for all of them, with what it leads to: other embedded resources, enums, maps with
  `fields:`. A type may lead to itself. For

      defmodule MyApp.Report.Column do
        use Ash.Resource, data_layer: :embedded

        attributes do
          attribute :name, :string, public?: true, allow_nil?: false
          attribute :width, :integer, public?: true, constraints: [min: 40, max: 1000]
          attribute :align, :atom, public?: true, allow_nil?: false, default: :left,
            constraints: [one_of: [:left, :right]]
        end
      end

  it is

      export type Column = {
        name: string
        width: number | null
        align: "left" | "right"
      }
      export type ColumnInput = {
        name: string
        width?: number | null
        align?: "left" | "right"
      }
      export const columnLimits = {
        width: { "max": 1000, "min": 40 },
        align: { "one_of": ["left","right"] },
      } as const

  - `Column` is what the page gets: every public attribute, also one with a default. `ColumnInput`
    is what it may send, by the primary create of the resource; it is left out when it would be the
    same. The keys inside are those of the attributes: a document goes into Ash as it was sent.
  - A union is `A | B`. A member with a `tag:` has it as a literal, always sent, so
    `switch (options.type)` tells them apart.
  - The limits are the constraints `min`, `max`, `greater_than`, `less_than`, `min_length`,
    `max_length` and `one_of`, `items` those of the elements of a list.
  - The name is the last word of the module; when two would be called the same, more of its words.

  A type that no act names, or one that needs another name, goes into `types:`

      ash_live_vue: [
        out: "assets/lib/screens",
        types: [
          MyApp.Report,
          {MyApp.Report.Column, "ReportColumn"},
          # a type with its own `cast_input`: Ash does not say what is in it, the page does
          {MyApp.Money, {:ts, "Money", "@/lib/money"}}
        ]
      ]

  A type with its own `cast_input` that is not listed so is `unknown`.
  """
  use Mix.Task.Compiler

  alias AshLiveVue.Mistake

  @impl true
  def run(_args) do
    config = Mix.Project.config()
    ebin = Mix.Project.compile_path(config)
    out = config[:ash_live_vue][:out] || "assets/js/screens"
    types = config[:ash_live_vue][:types] || []
    stamp = Path.join(Mix.Project.manifest_path(config), "compile.ash_live_vue")

    if File.read(stamp) == {:ok, state(ebin, out, types)} do
      {:noop, []}
    else
      problems = ebin |> screens() |> AshLiveVue.Gen.write(out, types)
      if problems == [], do: File.write!(stamp, state(ebin, out, types)), else: File.rm(stamp)
      if problems == [], do: contract(config)

      for {_module, mistake} <- problems,
          do: Mix.shell().error("error: #{Mistake.show(mistake)}\n")

      if problems != [], do: Mix.shell().error(summary(problems))
      diagnostics = Enum.map(problems, &diagnostic/1)

      {if(problems == [], do: :ok, else: :error), diagnostics}
    end
  end

  defp summary(problems) do
    screens =
      for {module, _} <- problems,
          uniq: true,
          do: if(module, do: inspect(module), else: "mix.exs")

    "ash_live_vue: #{length(problems)} mistake(s) in #{Enum.join(screens, ", ")}"
  end

  defp diagnostic({module, mistake}) do
    file =
      case mistake.at do
        {file, _line} -> Path.absname(file)
        nil when module == nil -> Path.absname("mix.exs")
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
  defp state(ebin, out, types) do
    own = :ash_live_vue |> Application.app_dir() |> Path.join("{ebin,priv}/*") |> Path.wildcard()
    files = Path.wildcard(Path.join(ebin, "*.beam")) ++ Path.wildcard(Path.join(out, "*")) ++ own

    for(f <- files, %{mtime: t, size: s} = File.stat!(f, time: :posix), do: {f, t, s})
    |> then(&:erlang.md5(:erlang.term_to_binary({&1, types})))
    |> Base.encode16()
  end
end
