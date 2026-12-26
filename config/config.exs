import Config

if config_env() == :test do
  config :ash, default_string_length_count: :codepoints
  config :logger, level: :warning
  config :ash_live_vue, ash_domains: [Demo], ecto_repos: [Demo.Repo]
  config :ash_live_vue, pubsub: Demo.PubSub, repo: Demo.Repo
  # what a page was given after its first render, for AshLiveVue.Rights
  config :live_vue, track_client_props: true

  config :ash_live_vue, Demo.Repo,
    url:
      System.get_env(
        "DATABASE_URL",
        "postgres://postgres:postgres@localhost:5432/ash_live_vue_test"
      ),
    pool: Ecto.Adapters.SQL.Sandbox,
    # rolled back tests leave dead rows, and the planner compiles plans for "big" empty tables
    parameters: [jit: "off"]

  config :ash_live_vue, Demo.Endpoint,
    secret_key_base: String.duplicate("only for tests ", 6),
    live_view: [signing_salt: "only for tests"],
    pubsub_server: Demo.PubSub,
    server: false
end
