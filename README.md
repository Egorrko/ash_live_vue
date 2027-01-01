# AshLiveVue

A LiveView whose Vue screen reads data and calls Ash actions, with no `handle_event`.
It is to [LiveVue](https://hex.pm/packages/live_vue) what AshPhoenix is to HEEx.

**An early version.** One application runs on it. Names and options still change without a
deprecation, and no support is promised. Depend on an exact commit.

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
- `useNew(act.create_team, () => ({ name: "" }))`: a form for a new record. The next one may be typed
  before the answer; a refusal leaves the text, a second press makes no second record.
- `useEdit(act.rename_team, () => team)`: a form that two people may have open at once. It sends the
  changed fields; one that another person has changed meanwhile is a refusal, not a lost change.
- `run`: a long query, or an answer that comes in parts; the page may stop it or ask for more.
- `upload`: a picked file with its progress and cancel, given to an act by `files:`.

An embedded resource or a union that an act takes or answers has its type in `types.ts`, declared
once, with its limits as constants (`mix help compile.ash_live_vue`):

```ts
import { columnLimits, type Column, type ColumnInput } from "@/lib/screens/types"
```

A mistake in a declaration stops `mix compile` with its place and what would be right:

```
error: act :several hides :usre_id, the action takes no such input
   --> lib/my_app_web/teams_live.ex:67:25
   |
65 |   act :several, Doc, :share,
   | ...
67 |     hide: [:table_id, :usre_id, :secret],
   |                       ^^^^^^^^
   = MyApp.Doc.share takes :table_id, :user_id
   = help: did you mean :user_id?
```

With [live_vue_contract](https://github.com/Egorrko/live_vue_contract) beside it, tests and
development also compare what an act answers with the type the page was promised
(`AshLiveVue.Contract`). `AshLiveVue.Rights` keeps who sees which records, with which fields, and who may
call which act as a table in a committed file: access opened by accident is a changed line of the diff.
It also tries the ids of other people's records, and `every_screen!/1` names the screens in no table.
`AshLiveVue.Rights.taken_away!/1` takes a right away while the page is open: nothing may go on there.
`AshLiveVue.AtOnce` finds what eight people at once carry out twice, and of two different edits at once the
one that is lost without a word; `AshLiveVue.Fuzz` presses everything at random. `mix ash_live_vue.checked`
names the screens that no test has put through these.

The options are in the docs of `AshLiveVue`. An event of the screen's own is still possible with
`handle_event`.

## Install

It needs Ash, LiveVue and, for `once`, AshPostgres.

```elixir
# mix.exs
compilers: Mix.compilers() ++ [:ash_live_vue],
ash_live_vue: [out: "assets/lib/screens"],
deps: [
  {:ash_live_vue, github: "Egorrko/ash_live_vue", ref: "<commit>"},
  # LiveVue 1.2.3 with fixes: no update is lost or applied twice while a call waits for its answer
  {:live_vue, github: "Egorrko/live_vue", ref: "6284a38c03c52aa8a75c5b6b42e8843c84ad6156", override: true}
]

# config/config.exs
config :ash_live_vue, pubsub: MyApp.PubSub, repo: MyApp.Repo

# each resource that a screen's data depends on
use Ash.Resource, notifiers: [AshLiveVue.Notifier], authorizers: [Ash.Policy.Authorizer]
```

For `once`: a migration that calls `AshLiveVue.Once.create_table()`, and in the root layout

```heex
<meta :if={assigns[:current_user]} name="ash-who" content={@current_user.id} />
```

Commit the generated files: the front end then builds and type-checks without Elixir.

## Tests

`mix test` needs PostgreSQL (`DATABASE_URL`, or `postgres:postgres@localhost`) and Node. The
screens of the tests live in a small application, `test/support/demo.ex`.

## Not covered

- Streams and pushes from the server; an upload past the server, straight to a storage.
- An action on a process rather than a table: `once` keeps its marks in the database.
- A change made in a raw `Ash.DataLayer.transaction` is not announced; use `Ash.transaction`.
