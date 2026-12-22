# BothSides

A part of `ash_live_vue` that needs neither LiveView nor Vue: a screen uses it to check a form before
it is sent, and an application may call it on its own.

Write a rule once in Elixir. Call the same rule from TypeScript, with types.

A form has to say "the fee is 6, you may send 300 more today" while the person types, and the
server has to check the same on submit. Usually that is the rule twice: in Elixir and in
TypeScript. Later one of them changes.

```elixir
defmodule Shop.Transfer do
  use BothSides

  @type limits :: %{balance: integer(), fee_pct: 0..90}

  @browser true
  @spec stop(integer(), limits()) :: :empty | :insufficient | nil
  def stop(amount, limits) do
    cond do
      amount < 1 -> :empty
      amount > limits.balance -> :insufficient
      true -> nil
    end
  end

  # no arguments: the value itself is written to the file, whatever it took to compute it
  @browser true
  def limits, do: %{comment_max: 60}
end
```

`mix compile` writes `transfer.js` and `transfer.d.ts`:

```ts
import { stop, limits } from "@/both_sides/transfer"

stop(100, { balance: 50, fee_pct: 5 }) // "insufficient"; the type is "empty" | "insufficient" | null
limits.comment_max // 60
```

## Install

```elixir
# mix.exs
compilers: Mix.compilers() ++ [:both_sides],
both_sides: [out: "assets/js/both_sides"],
deps: [{:ash_live_vue, "..."}]
```

Commit the generated files: the front end then builds and type-checks without Elixir. They ask
ESLint and Oxlint to skip them; tell the same to a search for unused exports (Knip).

## Test

```elixir
test "the browser answers as the server does" do
  BothSides.Parity.check!(Shop.Transfer)
end
```

It calls every shared function with random arguments of its `@spec` in Elixir and in Node and
compares the answers. Needs `node` in PATH. A call that the browser declines fails too. Chance
rarely hits "shares that sum to 100": give such calls whole, `cases: [split: [[100, shares]]]`.

It compares the two sides, not the rule with your intent: a mistake made once is now on both
sides. The rule still needs its own tests.

## Ash

The limits of an action are already in the resource. `BothSides.Ash.form/2` hands them to the form:

```elixir
@browser true
def connection, do: BothSides.Ash.form(Shop.Connection, :create)
```

```ts
import { check } from "@/both_sides/form"
import { connection } from "@/both_sides/forms"

connection.name.max_length // 64
check(connection, { name: "", port: 0 }) // { name: "required", port: "too_small", ... }
```

It reads required fields, lengths, `min` and `max`, `one_of`, `match`, and the validations
`present`, `match`, `one_of` and `string_length` that have no condition. Conditions, your own
validations and types with their own `cast_input` stay on the server: `check` may miss a problem
there. For a rule of your own write a function with `@browser true` and call it from the validation.

## What fits

- Pure functions: `case`, `cond`, `with`, `for`, recursion, maps, structs, tuples, most of `Enum`,
  `Map`, `List`, `String`, dates (`Date`, ISO calendar), regexes.
- Nearly everything else is a compile error that names the call in the way: databases, processes, time,
  Gettext, `DateTime`, `Decimal`, integers above 2^53.
- Return codes (`:too_small`), not texts: the page turns a code into words, and TypeScript checks
  that every code has them.

| Elixir | TypeScript |
|---|---|
| `integer()`, `float()` | `number` |
| `:a \| :b`, `nil` | `"a" \| "b"`, `null` |
| `%{key: t}`, a struct | `{ key: T }` |
| `{:ok, t} \| {:error, :bad}` | `["ok", T] \| ["error", "bad"]` |
| `Date.t()` | `string`, "2026-01-02" |

`price_range` becomes `priceRange`, `email?` becomes `email`; keys of maps stay as they are.

An argument the `@spec` forbids (`NaN`, `1.5` for an integer) throws a `TypeError`, so turn what a
person typed into a number first. If an exact answer is impossible the function throws
`Refuse`; it does not guess.

The browser's answer is for the person. The server runs the function on its own data and decides.

The runtime is about 10 KB gzipped, once per app. Functions of `Enum` and the like that several
rules call are written once, to `shared.js`.
