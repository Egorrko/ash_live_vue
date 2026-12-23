defmodule AshLiveVue.MixProject do
  use Mix.Project

  def project do
    [
      app: :ash_live_vue,
      version: "0.1.0-dev",
      elixir: "~> 1.18",
      elixirc_paths: if(Mix.env() == :test, do: ["lib", "test/support"], else: ["lib"]),
      deps: deps(),
      description: "Everything a person does on a Vue screen is an Ash action",
      source_url: "https://github.com/Egorrko/ash_live_vue",
      package: [licenses: ["MIT"], files: ~w(lib priv mix.exs README.md LICENSE usage-rules.md)]
    ]
  end

  def application, do: [extra_applications: [:logger]]

  defp deps do
    [
      {:ash, "~> 3.0"},
      {:phoenix_live_view, "~> 1.1"},
      {:ecto_sql, "~> 3.0"},
      {:ash_postgres, "~> 2.0", only: [:dev, :test]},
      {:live_vue_contract,
       github: "Egorrko/live_vue_contract",
       ref: "a29f636108195b0b24685ea6325bde46ea55cf5d",
       only: [:dev, :test]},
      {:simple_sat, "~> 0.1", only: [:dev, :test]},
      {:lazy_html, ">= 0.1.0", only: :test}
    ]
  end
end
