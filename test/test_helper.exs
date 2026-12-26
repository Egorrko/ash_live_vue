# the screens need PostgreSQL: DATABASE_URL, or postgres:postgres@localhost
_ = Demo.Repo.__adapter__().storage_up(Demo.Repo.config())

{:ok, _} =
  Supervisor.start_link([{Phoenix.PubSub, name: Demo.PubSub}, Demo.Repo, Demo.Endpoint],
    strategy: :one_for_one
  )

Ecto.Migrator.run(
  Demo.Repo,
  [{1, Demo.Migration}, {2, Cases.Migration}, {3, Lists.Migration}],
  :up,
  all: true,
  log: false
)

Ecto.Adapters.SQL.Sandbox.mode(Demo.Repo, :manual)
# where the library is weak on cases from live applications: `mix test --include weak`
ExUnit.start(exclude: [:weak])
