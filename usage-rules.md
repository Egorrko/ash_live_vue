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
import { useNew, useScreen } from "@/lib/screens/screen"
import { tasksLive } from "@/lib/screens/tasks-live"

const props = defineProps<{ tasks: { id: string; title: string }[] }>()
const { data, act, error } = useScreen(tasksLive, props)
const form = useNew(act.create_task, () => ({ title: "" }))
</script>

<template>
  <p v-if="error" role="alert">{{ error }}</p>
  <form @submit.prevent="form.save()">
    <input v-model="form.draft.title" aria-label="Title" />
    <button :disabled="!!act.create_task.problems(form.draft).title">Add</button>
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
  what the server has confirmed. A form is `useNew` or `useEdit` (below), never a copy of `props` by hand.
- What has changed in the props is a new object, so `watch(() => props.task, ...)` is called when a
  field of the task changes. An object kept from `setup` (`const task = props.task`) stays as it was:
  read `props.task` where it is used, or `computed`.
- Call `AshLiveVue.load(socket)` once in `mount`. After that never assign a `data` name yourself: it is
  read again when a resource or an assign named in `on:` changes. An assign changed in
  `handle_params` is told with `AshLiveVue.refresh(socket, [:filter])`.
- `on:` names every resource the loader reads, and every one that a policy of these looks into: with
  `exists(Member, ...)` or `relates_to_actor_via` in the policy of a card, `on: [Card, Member]`, or a
  person who is taken out of the board keeps seeing its cards. `AshLiveVue.Rights.taken_away!` finds it.
- For the records of one owner: `on: [{Task, owner_id: & &1.current_user.id}]`. Only the own id and the
  ids of `belongs_to` go there; any other field is a mistake at `mix compile`: name the resource alone.
- The loader passes the actor. It returns the value, `{:ok, value}` or `{:error, error}`; do not turn a
  failed read into an empty list.
- Two queries at once in a loader: `Task.Supervisor.async_nolink`. A `Task.async` that dies takes the
  screen with it.
- Before a value goes out of an enum (`one_of`), a migration changes the rows that have it: Ash cannot
  read such a row, and one of them fails the whole list.
- When the database is away or does not keep up, an open screen keeps its data and reads again by
  itself; an act that was carried out answers `ok`. Do not write a retry, a timer or a `rescue` for it:
  return the error of Ash as it is, for a `rescue` that gives `[]` shows an empty screen instead. A
  refusal is no outage: the open screen fails, and when the person may not open it either, they are left
  with the page of the status 403: give it words (`error_html/403.html.heex`). Under load,
  screens read again in turn, at most half of the pool at once; `config :ash_live_vue, reads: 5`
  changes that, and is needed when the data comes from another repo than `repo:`.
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
- The type of an embedded resource, a union or an enum inside of them is in `@/lib/screens/types`: `X` is
  got, `XInput` sent, `xLimits` has `min`, `max`, `max_length`, `one_of` by field. Do not write it or a
  limit again by hand. Its keys are those of the attributes (`page_size`). One that no act names goes
  into `types:` of `ash_live_vue` in `mix.exs`, as does a type with its own `cast_input`:
  `{MyApp.Money, {:ts, "Money", "@/lib/money"}}`; without that it is `unknown`.
- Never edit `assets/lib/screens/`: it is written by `mix compile` and committed.

## A form for a new record

Always with `useNew`, never with a `ref` that is emptied after a success: the answer may come when the
next record is being typed, and wipes it. The function gives what stands in the form at the start.

```ts
const form = useNew(act.create_task, () => ({ title: "", stage: null, boardId: props.board.id }))
// v-model="form.draft.title", @submit.prevent="form.save()"
if ((await form.save()).ok) open.value = false
```

- After a success a field goes back to its start, unless it was changed after it was sent. After a
  refusal everything stays.
- Do not disable the button while a save is pending: the same sent again before the answer is one
  record, something else is the next one.
- A create almost always has `once: true`. Without it, no connection is a refusal at once ("No
  connection. Try again."), and when the answer is lost the person has to look whether it was done:
  a second press then makes a second record.
- `null` stands for what is not chosen yet. An input that is not in the form goes to
  `form.save({ comment })`; a required one is then asked for by the types.
- A field nobody has touched follows the function: `boardId` above is that of the board now open.
- `form.reset()` drops what was written.
- What must happen after a success also when it is answered only after a reload: the third argument of
  `useScreen`, `{ create_task(answer, input) { ... } }`. Never empty a form there.

## A form that edits a record

Always with `useEdit`, never with a copy of the record made by hand: a copy sends every field, and
writes over what another person has saved since the form was opened. The act needs nothing for it.
A field of an embedded resource, a union or a map is not compared, and `act.<name>.fields` is without
it: such a document is guarded by a revision of its own, in the action.

```vue
<script setup lang="ts">
const { data, act, error } = useScreen(tasksLive, props)
const openId = ref<string | null>(null)
const form = useEdit(act.update_task, () => data.tasks.find(t => t.id === openId.value))
</script>

<template>
  <form v-if="openId" @submit.prevent="form.save()">
    <input v-model="form.draft.title" aria-label="Title" />
    <p v-if="form.clash.title" role="alert">
      Someone else wrote: {{ form.clash.title.theirs }}
      <button type="button" @click="form.keep('title')">Keep mine</button>
      <button type="button" @click="form.take('title')">Take theirs</button>
    </p>
    <button :disabled="!form.changed.length">Save</button>
    <p v-if="form.gone">This task has been deleted.</p>
  </form>
</template>
```

- It sends the changed fields only, with what they were; the `UPDATE` itself asks whether they still
  are. Two people with different fields both get through; two who put the same do too.
- One field, two values: the second save is refused with the code `conflict` and the `field`, nothing of
  it is written, the text stays in the form. Show `form.clash` for every field of the form: without it the
  person sees the refusal and cannot get past it. `keep` is their decision to write over; then they save.
- A field nobody has touched here follows `data`. Do not disable the button while a save is pending: a
  second save is no conflict with the first.
- The record in `data` has the fields under the names of the act's inputs and with their values: a date
  as `Date.to_iso8601/1` gives it, a text not cut, a number not rounded. Format in the template. An empty
  text for nil is fine.
- Arguments, maps and embedded records are not in the form (the type of `form.draft` says so): give them to
  `form.save({ comment })`. They are written as they come, over another's.
- The record opened is another one: the form starts anew with it, what was typed for the first is gone.
- `form.reset()` drops what was changed; call it when the person closes the form without saving.
- `conflict` in another language: `%AshLiveVue.Conflict{}` in `config :ash_live_vue, error:`.
- A button that sets one thing (`done: true`) stays a plain `act.x({ id, done: true })`.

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
| a slow read | `data ..., async: true, loading: fn _ -> nil end`: nil until the first rows and after a change of a filter; a change of records leaves the old ones until the new are there |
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
- The code `gone`: the record is not there, or this person may not see it. `conflict`: somebody else was
  quicker, nothing is written.
- The code `no_act`: the page called an act or sent an input that the screen does not have, also an act
  that a tab has kept since before a deploy.
- `act.x.problems(input)` gives the codes by field before sending, by the same constraints. It is
  a hint; the server checks again.
- A refusal in the application's own words, from a generic action:
  `{:error, AshLiveVue.Refusal.new(:too_many, "You already have 5")}`.

## What is not announced

The screens hear Ash notifications. They do not hear `Ash.bulk_*` without `notify?: true`, an action
inside `Repo.transaction` (use `Ash.transact`), raw SQL, or a cascade of the database. After one of
these: `AshLiveVue.changed(Task)`, or `AshLiveVue.changed(Task, owner_id: id)` for the screens of one owner.

## When Ash is not enough

A hot read or a write of many rows by one SQL statement does not leave the library:

- A read: the loader is a plain function. Let it run an Ecto query over the resource (`from t in Task`) or
  SQL, and give a map. No policy is asked there: put the person into the `WHERE`.
- A write: a generic action whose `run` does the SQL, declared as any `act`. Its policies, its typed
  input, `once` and the refusals stay. Say what it changed beside the SQL:

```elixir
action :paint, :integer do
  argument :board_id, :uuid, allow_nil?: false
  argument :cells, {:array, :integer}, allow_nil?: false

  run fn %{arguments: %{board_id: board, cells: cells}}, _context ->
    %{num_rows: painted} = Repo.query!(@paint, [Ecto.UUID.dump!(board), cells])
    AshLiveVue.changed(Cell, board_id: board)
    {:ok, painted}
  end
end
```

Begin with the plain Ash action, and go there with a measurement in hand.

## When it does not work

- `mix compile` prints every mistake of the declarations with its line, a note and the fix. Follow the
  `help:` line; do not work around it with a `handle_event`.
- An act is refused and you do not see why: the log at level `debug` names the policy check.
- "Reload the page and try again": the log has a warning with the name the page sent and those the
  screen has.
- Every save of a form is a `conflict` and `theirs` is what the person saw: the loader gives the field
  otherwise than the record holds it (cut, rounded, formatted).
- Data does not change after an act: the resource is missing from `on:`, or the write is one of those
  not announced.

## Tests

```elixir
import AshLiveVue.Test, only: [act: 2, act: 3, act: 4, set: 2]

test "a stranger may not delete a task", %{conn: conn} do
  {:ok, view, _html} = live(conn, ~p"/tasks")
  assert %{ok: false, code: "forbidden"} = act(view, :delete_task, %{id: task.id})
end
```

What the page shows is in its props, not in the HTML: `LiveVue.Test.get_vue(view, name: "Tasks").props`,
with `config :live_vue, track_client_props: true` in `config/test.exs`.

`act/3` takes the keys of the page (`teamId`) and gives its answer. What the page saw goes beside it, a
list for each field: `act(view, :update_task, %{id: id, title: "b"}, %{"was" => %{title: ["a"]}})`. Test each act once for a person who
may and once for one who may not; the rules of the action itself are tested on the action.

### A table of the rights

`AshLiveVue.Rights` opens each named screen as each kind of person and writes down what reached the page
and which acts went through. Every application with a login has this test; a new screen goes into it:

```elixir
test "who sees and does what", ctx do
  AshLiveVue.Rights.check!("test/rights.txt",
    people: [owner: ctx.owner, member: ctx.member, stranger: ctx.stranger, nobody: nil],
    # of each resource one that is theirs and one of somebody else, with titles that differ
    records: [home: ctx.home, theirs: ctx.strangers_list, milk: ctx.milk, secret: ctx.strangers_item],
    open: fn _screen, person, path -> live(log_in(person), path) end,
    paths: %{MyAppWeb.ListLive => ~p"/lists/#{ctx.home}"},
    acts: %{
      MyAppWeb.ListLive => [
        rename_list: %{id: ctx.home.id, title: "x"},
        delete_item: %{id: ctx.milk.id}
      ]
    }
  )
end

test "every screen is in a table of rights", do: AshLiveVue.Rights.every_screen!()
```

`log_in` gives a conn, also for `nil`. `config/test.exs` needs
`config :live_vue, track_client_props: true`. The file, in part:

```
MyAppWeb.ListLive
owner    member   stranger  nobody
yes      yes      no page   no page  open /lists/home
no page  no page  yes       no page  open /lists/theirs
sees     sees     no page   no page  items, milk  {id, title}
-        -        no page   no page  secret  not on the page
yes      no       unseen    no page  rename_list  List.rename(id, title)
unseen   unseen   yes       no page  rename_list, id: theirs  List.rename(id, title)
```

- `RIGHTS=update mix test <file>` writes the file. Before the commit read every `yes` and every `sees`
  and ask: may this person? Each one that the task did not ask for is a hole: fix the policy, the
  loader or the `mount`, then write the file again. Name the changed lines in your report.
- `sees` of somebody else's record: the policy is open, the read has no `actor:`, or the loader lacks its
  filter. A field in `{...}` that the page does not show (`email`, `hashed_password`): take it out of the
  map of the loader.
- `yes` in `open /lists/theirs` or in `rename_list, id: theirs` under one who has no right to it: the page or
  the act takes any id. The library tries these by itself from `records:`.
- A new act fails the test until it has an example that somebody gets through; a screen without acts is
  `MyAppWeb.HomeLive => []`. Where the state of a record decides, several with names:
  `delete_item: [open: %{id: ...}, bought: %{id: ...}]`.
- `every_screen!` is red for a screen in no table and says what to write. An exception is for a screen
  that shows and does the same for everybody, with the reason:
  `every_screen!(except: [{MyAppWeb.AboutLive, "a text, no data"}])`.
- An older table without `records:` stays valid. Add them, and the new lines are to be read once.
- It does not see: text written in HEEx instead of a prop, slots, answers of acts, what a `state` (a
  filter, the next page of rows) brings, values of an input without an example, rules that are
  validations. Test these by hand.

### A right taken away from an open page

```elixir
test "who is taken off the list is out at once", ctx do
  AshLiveVue.Rights.taken_away!(
    open: fn _screen -> live(log_in(ctx.member), ~p"/lists/#{ctx.home}") end,
    take: fn -> Lists.remove_member!(ctx.membership, actor: ctx.owner) end,
    records: [home: ctx.home, milk: ctx.milk],
    acts: %{MyAppWeb.ListLive => [rename_list: %{id: ctx.home.id, title: "x"}, delete_item: %{id: ctx.milk.id}]}
  )
end
```

It opens the page as the person who has the right, calls `take`, then every act through the open page: each
has to be refused. What the page still has of `records:`, and one opened anew does not, is red too. One
such test for each way a right is given and taken: a membership, a role, a ban.

- "the actor is the person as they were at the mount": `actor: &fresh_user/1` of the act, the same in the loader.
- "stays on the open page until something else makes it read again": name in `on:` the resource that gives the right.
- `take` is the action of the application, not SQL: the screens hear of that one.
- An act that may go on: `still: %{MyAppWeb.ListLive => [leave_list: "anybody may leave"]}`.

### Everything at once

```elixir
test "the screen of the tasks takes anything", %{conn: conn, user: user} do
  Board.create_task!(%{title: "Milk"}, actor: user)
  AshLiveVue.Fuzz.check!(fn -> live(conn, ~p"/tasks") end)
end
```

It calls the acts, states and runs of the screen at random, 200 steps by default, right inputs and
wrong ones, and fails when the screen dies, an act raises or fails in general words, or an answer is
not what the client is promised. A refusal is not a failure. One such test for each screen, and for each
kind of a person who sees it differently.

- **The actions are really carried out**: letters, payments, calls of other services. Stub them, or
  `except: [:pay]`. Only the database is put back, so the test needs the sandbox of Ecto; a
  resource in memory (Ets) is emptied by hand, `Ash.DataLayer.Ets.stop/1` in `on_exit`.
- Put records on the screen first. Then look at what the call returns once (`IO.inspect`): an act with
  `ok: 0` was not tested. What the types do not tell is given in
  `values: %{invite: %{name: ["ann"]}}`.
- To repeat a failure: `mix test path:line --seed N` with the seed of the message, which also lists
  the steps. Make a plain test with `act/3` of them, then fix. Do not hide the failure with `except:`.
- It does not see rights or meaning: an act that lets a stranger in is a success to it. The tests of
  each act for one who may and one who may not stay.

### Two people at once

```elixir
test "nothing on the screen of the tools happens twice", %{conn: conn, user: user} do
  Store.create_tool!(%{name: "Drill"}, actor: user)
  AshLiveVue.AtOnce.check!(fn -> live(conn, ~p"/tools") end)
end
```

It makes the same call of each act eight times one after another, then eight times at once, and fails
when more get through at once. The tests above call one at a time and never see this. One such test for
each screen where something may be done only once, or only so many times.

- A failure is a real hole, and a check of a record read before cannot close it: it looks before the others have written.
  Do one of these, then run the test again:
  - one row of a kind: an identity, for a part of the rows with `where:`
    (`identity :one_open, [:tool_id], where: expr(is_nil(returned_at))` and `identity_wheres_to_sql` in
    `postgres`), and its migration
  - a record goes to another state: `change filter(expr(status == :free))` in the update
  - a number of rows, a sum: `Ash.get!(Tool, id, lock: :for_update, authorize?: false)` in a
    `before_action`, and count after it, in the same one
- The calls go to a second database, `<database of the tests>_at_once`, made by the migrations of the
  repo at the first run. The role of the tests has to be a superuser. The test may be `async: true`.
- **The actions are really carried out**, up to 50 times each: stub the letters and the payments that an
  action makes itself, or `except: [:pay]`. Jobs of Oban and notifications are not sent.
- Look once at what it returns. `untested` has the acts that nobody got through, with their answer: give
  the screen a record, or `values:`. `in_turn: 8` of what should happen once is a rule that the action
  does not have: add it.

Then it makes two calls at once that differ in one input (two titles of one record), and two with one
input each (a title, a text). Either one is refused, or both are kept: "both are told it is saved, and
the first is lost" is a real loss.

- A form that edits a record: `useEdit` in the page. The test finds `useEdit(act.rename` in the Vue files,
  or a call with `was:`, and leaves those fields out.
- An action that reads a document, changes a part and writes it whole: `change get_and_lock_for_update()`
  before the change, or a condition on the revision that was read.
- The last one is to win (a status that anybody sets): `last_wins: [set_status: "the last word is right"]`.
  It stands for every input of the act. Never write such a reason to get a test green: who loses what they wrote, and do they see it?
- It does not see one act against another (the title by one, the text of the same document by the other),
  nor an input that is true or false.

### No screen without them

Each check that passes leaves a mark. After all tests `MIX_ENV=test mix ash_live_vue.checked` names the
screens that no test has put through `Rights.check!`, `AtOnce.check!` (one with acts) and `Fuzz.check!`
(one with acts, states or parts). Empty `_build/ash_live_vue_checked` before the run. An exception, with
its reason, in `config/test.exs`:
`config :ash_live_vue, unchecked: [{MyAppWeb.AboutLive, [:rights], "a text, the same for everybody"}]`.
