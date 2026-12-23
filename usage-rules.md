# Rules for working with AshLiveVue

A LiveView whose Vue screen reads data and calls Ash actions. The screen declares `data` and
`act`; `mix compile` writes a typed client; Vue calls it with `useScreen`. No `handle_event`, no
`pushEvent`, no PubSub by hand.

## A whole screen

```elixir
# the resource: an authorizer (required for an act) and the notifier (required for `on:`)
use Ash.Resource,
  domain: MyApp.Board,
  data_layer: AshPostgres.DataLayer,
  authorizers: [Ash.Policy.Authorizer],
  notifiers: [AshLiveVue.Notifier]
```

```elixir
defmodule MyAppWeb.TasksLive do
  use MyAppWeb, :live_view
  use AshLiveVue

  alias MyApp.Board
  alias MyApp.Board.Task

  data :tasks, &tasks/1, on: [Task]

  act :create_task, Task, :create, once: true
  act :rename_task, Task, :update, instant: true, once: true
  act :delete_task, Task, :destroy, instant: true, once: true

  @impl true
  def mount(_params, _session, socket), do: {:ok, AshLiveVue.load(socket)}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash}>
      <.vue tasks={@tasks} v-component="Tasks" />
    </Layouts.app>
    """
  end

  # plain maps with the keys of the page, never the records themselves
  defp tasks(%{current_user: user}) do
    with {:ok, tasks} <- Board.list_tasks(actor: user),
         do: {:ok, Enum.map(tasks, &%{id: &1.id, title: &1.title})}
  end
end
```

```vue
<script setup lang="ts">
import { ref } from "vue"
import { useScreen } from "@/lib/screens/screen"
import { tasksLive } from "@/lib/screens/tasks-live"

const props = defineProps<{ tasks: { id: string; title: string }[] }>()
const title = ref("")
const { data, act, error, pending } = useScreen(tasksLive, props, {
  // after a success, also of an act that was answered only after a reload
  create_task() { title.value = "" },
})
</script>

<template>
  <p v-if="error" role="alert">{{ error }}</p>
  <form @submit.prevent="act.create_task({ title })">
    <input v-model="title" aria-label="Title" />
    <button :disabled="pending.create_task || !!act.create_task.problems({ title }).title">Add</button>
  </form>
  <ul>
    <li v-for="task in data.tasks" :key="task.id">
      {{ task.title }}
      <button @click="act.delete_task({ id: task.id })">Delete</button>
    </li>
  </ul>
</template>
```

## Rules

- Everything a person changes is an Ash action, declared with `act`. A rule, a right or a side
  effect goes into the action (validation, policy, change), not into the LiveView or the Vue file.
- The screen reads `data.x` in Vue, not `props.x`: `data` has the `instant` changes in it. `props` is
  what the server has confirmed; a form's draft follows `props`.
- Call `AshLiveVue.load(socket)` once in `mount`. After that never assign a `data` name yourself: it is
  read again when a resource or an assign named in `on:` changes. An assign changed in
  `handle_params` is told with `AshLiveVue.refresh(socket, [:filter])`.
- `on:` names every resource the loader reads. For the records of one owner:
  `on: [{Task, owner_id: & &1.current_user.id}]`.
- The loader passes the actor. It returns the value, `{:ok, value}` or `{:error, error}`; do not turn a
  failed read into an empty list.
- The actor of every act is `@current_user`; assign it in an `on_mount` that stands before the data.
  It is the person as they were at the mount. When a policy reads the actor's own fields (a role, a
  ban) and a right taken away must end at once, read the person again:
  `actor: &fresh_user/1` of the act, and the same in the loader. A policy that looks into another
  table (a membership) is fresh without it.
- Keys: the names of acts and of `data` stay as declared (`act.create_task`), the inputs of an act are
  camelCase on the page (`team_id` -> `teamId`). An update or a destroy takes `id`.
- Only public attributes in `accept` and public arguments reach the page's input. What the server knows
  (an owner, a tenant, the document of the screen) is not an input: set it in the action
  (`relate_actor`) or with `add: &%{board_id: &1.board.id}` and `hide: [:board_id]`.
- A create or an update answers `{ id }`, a destroy `null`. Read the rest from `data`. When the page
  needs another answer: `show: &row/2` with `returns: {:ts, "Row", "@/lib/rows"}`.
- Never edit `assets/lib/screens/`: it is written by `mix compile` and committed.

## Which option

| Need | Option |
|---|---|
| show an update or a destroy before the answer | `instant: true` |
| survive a lost connection and a reload, carried out once | `once: true` |
| navigate or flash after a success | `then: fn answer, socket -> ... end`, not with `once` |
| words of a refusal by a policy | `refused: "Only an admin may do this"`; for all acts, on `use AshLiveVue` |
| a slow action that must not block the screen | `async: true`, not with `once` or `then` |
| what is open or filtered, and must outlive a reload | the address: `handle_params` assigns it, then `AshLiveVue.refresh(socket, [:filter])` |
| a passing choice (a page of rows, a sort) | `state :offset, 0`, name it in `on:` of the data, `set({ offset: 50 })` in Vue; back to the default after a lost connection |
| a slow read | `data ..., async: true, loading: fn _ -> nil end` |
| a query whose result comes later or in parts | `run` (`AshLiveVue.Run`) |
| a file | `upload` and `files:` of an act (`AshLiveVue.Upload`) |

`once` is right for most creates, updates and destroys. It is wrong for an action that sends a letter
or calls another service itself: put that into an Oban job started in the action's transaction.

What does not belong to a record (a timer, a cursor, a control of a running process) stays an ordinary
`handle_event` beside the acts.

## Refusals

- `await act.x(input)` never throws: `{ ok: true, data }` or `{ ok: false, code, error, field? }`.
  `error` of `useScreen` already has the text; show it once on the screen. `{ quiet: true }` as the
  second argument keeps it out of there, for a form that shows it itself.
- `field` is the input the refusal is about (camelCase): show the text beside it. An error of the
  application's own names it from `config :ash_live_vue, error: {Mod, :fun}`, which may return
  `{text, :field}`.
- The words of a field come from the action:
  `Ash.Changeset.add_error(changeset, field: :name, message: "Nobody has this name")` reaches the page
  as they are written, with `field: "name"`. Rules of Ash itself answer in English
  ("length must be less than or equal to 80"); translate them in `config :ash_live_vue, error:`.
- The code `no_act`: the page called an act or sent an input that the screen does not have.
- `act.x.problems(input)` gives the codes by field before sending, by the same constraints. It is
  a hint; the server checks again.
- A refusal in the application's own words, from a generic action:
  `{:error, AshLiveVue.Refusal.new(:too_many, "You already have 5")}`.

## What is not announced

The screens hear Ash notifications. They do not hear `Ash.bulk_*` without `notify?: true`, an action
inside `Repo.transaction` (use `Ash.transact`), raw SQL, or a cascade of the database.

## When it does not work

- `mix compile` prints every mistake of the declarations with its line, a note and the fix. Follow the
  `help:` line; do not work around it with a `handle_event`.
- An act is refused and you do not see why: the log at level `debug` names the policy check.
- "Reload the page and try again": the log has a warning with the name the page sent and those the
  screen has.
- Data does not change after an act: the resource is missing from `on:`, or the write is one of those
  not announced.

## Tests

```elixir
import AshLiveVue.Test, only: [act: 2, act: 3, set: 2]

test "a stranger may not delete a task", %{conn: conn} do
  {:ok, view, _html} = live(conn, ~p"/tasks")
  assert %{ok: false, code: "forbidden"} = act(view, :delete_task, %{id: task.id})
end
```

What the page shows is in its props, not in the HTML: `LiveVue.Test.get_vue(view, name: "Tasks").props`,
with `config :live_vue, enable_props_diff: false` in `config/test.exs`.

`act/3` takes the keys of the page (`teamId`) and gives its answer. Test each act once for a person who
may and once for one who may not; the rules of the action itself are tested on the action.
