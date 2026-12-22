# AshLiveVue

A LiveView whose Vue screen reads data and calls Ash actions, with no `handle_event`.
It is to [LiveVue](https://hex.pm/packages/live_vue) what AshPhoenix is to HEEx.

```elixir
defmodule MyAppWeb.TeamsLive do
  use MyAppWeb, :live_view
  use AshLiveVue

  data :teams, &MyApp.list_teams(&1.current_user), on: [Team, TeamMember]

  act :create_team, Team, :create, once: true
  act :rename_team, Team, :update, instant: true, once: true
end
```

`mix compile` writes a typed client for the screen:

```ts
const { data, act, error } = useScreen(teamsLive, props)
await act.rename_team({ id, name })
```

- The rights, the checks and the words of a refusal are those of the Ash action.
- `data` is read again when its resources change, whoever changed them.
- `act.create_team.problems(input)` checks the form in the browser by the rules of the action
  (`BothSides`, [docs/both_sides.md](docs/both_sides.md): any rule in Elixir, called from
  TypeScript); the server checks again.
- `instant`: the change is shown at once and taken back on a refusal.
- `once`: the call survives a lost connection and a reload, and is carried out once.
- `run`: a long query, or an answer that comes in parts and may be stopped.
- `upload`: a picked file with its progress and cancel, given to an act by `files:`.

The options are in the docs of `AshLiveVue`. An event of the screen's own is still possible with
`handle_event`.

## Not covered

- Streams and pushes from the server; an upload past the server, straight to a storage.
- An action on a process rather than a table: `once` keeps its marks in the database. A sketch by
  a neighbouring project is in `drafts/live-acts.patch`; it is not merged.
- A change made in a raw `Ash.DataLayer.transaction` is not announced; use `Ash.transaction`.
