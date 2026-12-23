// The cases of priv/edit.ts, run by test/ash_live_vue/edit_test.exs. A small table stands for the
// server: it takes an update as AshLiveVue.Was does.
import assert from "node:assert/strict"
import { test } from "node:test"
import { answered, blank as empty, changed, clash, created, filled, follow, keep, merge, open, refill, restore, send, single, take } from "../../priv/edit.ts"

const blank = v => (v === "" || v == null ? null : v)

function table(record) {
  return {
    record,
    update(input, was) {
      for (const f of Object.keys(was))
        if (![...was[f], input[f]].some(v => blank(v) === blank(record[f]))) return { ok: false, code: "conflict", field: f }
      Object.assign(record, input)
      return { ok: true }
    },
  }
}
const form = db => open("1", { ...db.record })
function save(edit, db) {
  const { input, was, sent } = send(edit)
  const reply = db.update(input, was)
  answered(edit, sent, reply)
  merge(edit, { ...db.record })
  return { input, was, reply }
}

test("only what is changed is sent, with what it was", () => {
  const db = table({ name: "A", share: 40 })
  const a = form(db)
  a.draft.share = 55
  assert.deepEqual(save(a, db), { input: { share: 55 }, was: { share: [40] }, reply: { ok: true } })
  assert.deepEqual(changed(a), [])
})

test("different fields: both stay", () => {
  const db = table({ name: "A", share: 40 })
  const [a, b] = [form(db), form(db)]
  a.draft.share = 55
  b.draft.name = "B"
  save(a, db)
  assert.equal(save(b, db).reply.ok, true)
  assert.deepEqual(db.record, { name: "B", share: 55 })
  assert.equal(b.draft.share, 55)
})

test("one field: refused, the text stays, theirs is seen; then replaced knowingly", () => {
  const db = table({ name: "A" })
  const [a, b] = [form(db), form(db)]
  a.draft.name = "theirs"
  b.draft.name = "mine"
  save(a, db)
  assert.deepEqual(clash(b), {})
  assert.equal(save(b, db).reply.code, "conflict")
  assert.equal(b.draft.name, "mine")
  assert.deepEqual(clash(b), { name: { theirs: "theirs" } })
  keep(b, "name")
  assert.deepEqual(clash(b), {})
  assert.deepEqual(changed(b), ["name"])
  assert.equal(save(b, db).reply.ok, true)
  assert.equal(db.record.name, "mine")
})

test("replaced knowingly, and a third one wrote in between: refused again", () => {
  const db = table({ name: "A" })
  const b = form(db)
  b.draft.name = "mine"
  db.record.name = "second"
  merge(b, { ...db.record })
  keep(b, "name")
  db.record.name = "third"
  assert.equal(save(b, db).reply.code, "conflict")
  assert.deepEqual(clash(b), { name: { theirs: "third" } })
})

test("theirs is taken", () => {
  const db = table({ name: "A" })
  const b = form(db)
  b.draft.name = "mine"
  merge(b, { name: "theirs" })
  take(b, "name")
  assert.deepEqual([b.draft.name, changed(b), clash(b)], ["theirs", [], {}])
})

test("both put the same: nothing to tell", () => {
  const db = table({ name: "A" })
  const b = form(db)
  b.draft.name = "same"
  merge(b, { name: "same" })
  assert.deepEqual([changed(b), clash(b)], [[], {}])
})

test("a change of another: an untouched field follows, a touched one stays", () => {
  const b = form(table({ name: "A", text: "x" }))
  b.draft.text = "I write"
  merge(b, { name: "theirs", text: "their text" })
  assert.deepEqual(b.draft, { name: "theirs", text: "I write" })
  assert.deepEqual(clash(b), { text: { theirs: "their text" } })
  // the other takes it back
  merge(b, { name: "theirs", text: "x" })
  assert.deepEqual(clash(b), {})
})

test("two saves in a row, the second before the first is answered", () => {
  const db = table({ name: "A" })
  const a = form(db)
  a.draft.name = "B"
  const one = send(a)
  a.draft.name = "C"
  const two = send(a)
  assert.deepEqual(two.was, { name: ["A", "B"] })
  answered(a, one.sent, db.update(one.input, one.was))
  merge(a, { name: "B" })
  answered(a, two.sent, db.update(two.input, two.was))
  merge(a, { name: "C" })
  assert.deepEqual([db.record.name, a.draft.name, changed(a), clash(a)], ["C", "C", [], {}])
  assert.equal(save(a, db).reply.ok, true)
})

test("typed on while the save was on its way: not a conflict with oneself", () => {
  const db = table({ name: "A" })
  const a = form(db)
  a.draft.name = "B "
  const one = send(a)
  a.draft.name = "B and more"
  db.record.name = "B"
  answered(a, one.sent, { ok: true })
  merge(a, { name: "B" })
  assert.deepEqual([a.draft.name, clash(a)], ["B and more", {}])
  assert.equal(save(a, db).reply.ok, true)
})

test("the answer was lost, the act was carried out: the next save is no conflict", () => {
  const db = table({ name: "A" })
  const a = form(db)
  a.draft.name = "B"
  const one = send(a)
  db.update(one.input, one.was)
  answered(a, one.sent, { ok: false, code: "lost" })
  a.draft.name = "C"
  merge(a, { name: "B" })
  assert.deepEqual(clash(a), {})
  assert.equal(save(a, db).reply.ok, true)
})

test("a value that was sent and gave way is another's when it comes back", () => {
  const db = table({ name: "A" })
  const a = form(db)
  a.draft.name = "B"
  save(a, db)
  a.draft.name = "C"
  save(a, db)
  db.record.name = "B"
  a.draft.name = "D"
  assert.equal(save(a, db).reply.code, "conflict")
})

test("shown before the answer and taken back: the text stays", () => {
  const a = form(table({ name: "A" }))
  a.draft.name = "B"
  const one = send(a)
  merge(a, { name: "B" })
  answered(a, one.sent, { ok: false, code: "invalid" })
  merge(a, { name: "A" })
  assert.deepEqual([a.draft.name, changed(a), clash(a)], ["B", ["name"], {}])
})

test("the data comes after the answer: the saved text does not jump back", () => {
  const a = form(table({ name: "A" }))
  a.draft.name = "B"
  const one = send(a)
  answered(a, one.sent, { ok: true })
  merge(a, { name: "A" })
  assert.equal(a.draft.name, "B")
  merge(a, { name: "theirs" })
  assert.equal(a.draft.name, "theirs")
})

test("a conflict that the data does not show is told, and can be written over", () => {
  const db = table({ name: "Aaa..." })
  const b = open("1", { name: "Aaa" })
  b.draft.name = "mine"
  const one = send(b)
  answered(b, one.sent, db.update(one.input, one.was))
  merge(b, { name: "Aaa" })
  assert.deepEqual(clash(b), { name: { theirs: "Aaa" } })
  keep(b, "name")
  assert.deepEqual(send(b).was, {})
})

test("an empty input and null are one; 0 and false are values", () => {
  const a = form(table({ name: null, share: 0, open: false, tags: null }))
  a.draft.name = ""
  assert.deepEqual(changed(a), [])
  a.draft.share = null
  a.draft.open = null
  assert.deepEqual(changed(a), ["share", "open"])
})

test("a list changed in place is a change, the record of the page is not touched", () => {
  const record = { tags: ["a"] }
  const a = open("1", record)
  a.draft.tags.push("b")
  assert.deepEqual([changed(a), record.tags], [["tags"], ["a"]])
})

test("the refused save of a page that was reloaded: the text is back, theirs is seen", () => {
  const a = form(table({ name: "theirs", text: "x" }))
  restore(a, { id: "1", name: "mine" }, { name: ["A"] }, { ok: false, code: "conflict", field: "name" })
  assert.deepEqual([a.draft, changed(a), clash(a)], [{ name: "mine", text: "x" }, ["name"], { name: { theirs: "theirs" } }])
  keep(a, "name")
  assert.deepEqual(send(a).was, { name: ["theirs"] })
})

test("the same, the data is still behind: the conflict is told all the same", () => {
  const a = form(table({ name: "A" }))
  restore(a, { id: "1", name: "mine" }, { name: ["A"] }, { ok: false, code: "conflict", field: "name" })
  assert.deepEqual(clash(a), { name: { theirs: "A" } })
  merge(a, { name: "theirs" })
  assert.deepEqual(clash(a), { name: { theirs: "theirs" } })
})

test("two refused saves of one field: the last text is back; what is typed by then stays", () => {
  const refused = { ok: false, code: "late" }
  const a = form(table({ name: "A", text: "x" }))
  a.draft.text = "typed anew"
  restore(a, { id: "1", name: "B", text: "old" }, { name: ["A"], text: ["x"] }, refused)
  restore(a, { id: "1", name: "C" }, { name: ["A", "B"] }, refused)
  assert.deepEqual([a.draft, clash(a)], [{ name: "C", text: "typed anew" }, {}])
})

test("a save of one's own went through before the refused one: no other's change", () => {
  const a = form(table({ name: "B" }))
  restore(a, { id: "1", name: "C" }, { name: ["A", "B"] }, { ok: false, code: "late" })
  assert.deepEqual([a.draft.name, clash(a)], ["C", {}])
})

// ---- a new record ----

test("a new one: after a success only what has not changed since is emptied", () => {
  const a = empty({ name: "", stage: "draft", tags: [] })
  a.draft.name = "one"
  a.draft.stage = "open"
  a.draft.tags.push("x")
  const sent = filled(a)
  a.draft.name = "two"
  created(a, sent, { name: "", stage: "draft", tags: [] })
  assert.deepEqual(a.draft, { name: "two", stage: "draft", tags: [] })
})

test("a new one: a list changed in place after it was sent stays", () => {
  const a = empty({ tags: [] })
  a.draft.tags.push("x")
  const sent = filled(a)
  a.draft.tags.push("y")
  created(a, sent, { tags: [] })
  assert.deepEqual([sent.tags, a.draft.tags], [["x"], ["x", "y"]])
})

test("a new one: a map is its own, changed in place it is a change", () => {
  const start = { meta: { a: 1 } }
  const a = empty(start)
  const sent = filled(a)
  a.draft.meta.a = 2
  created(a, sent, start)
  assert.deepEqual([start, sent, a.draft], [{ meta: { a: 1 } }, { meta: { a: 1 } }, { meta: { a: 2 } }])
})

test("a new one: two on their way, each answer empties its own only", () => {
  const a = empty({ name: "" })
  a.draft.name = "one"
  const one = filled(a)
  a.draft.name = "two"
  const two = filled(a)
  created(a, one, { name: "" })
  assert.equal(a.draft.name, "two")
  created(a, two, { name: "" })
  assert.equal(a.draft.name, "")
})

test("a new one: an untouched field follows its beginning, a touched one stays", () => {
  const a = empty({ name: "", boardId: "1" })
  a.draft.name = "typed"
  follow(a, { name: "New", boardId: "2" })
  assert.deepEqual(a.draft, { name: "typed", boardId: "2" })
})

test("a new one: the refused text of a page that was reloaded goes into an untouched form only", () => {
  const a = empty({ name: "", note: "" })
  assert.equal(refill(a, { name: "late", note: "n" }), true)
  assert.deepEqual(a.draft, { name: "late", note: "n" })
  assert.equal(refill(a, { name: "other" }), false)
  // something the form does not show: whose form it was is not known
  const b = empty({ name: "" })
  assert.equal(refill(b, { name: "late", boardId: "2" }), false)
  assert.deepEqual([a.draft.name, b.draft.name], ["late", ""])
})

test("a second press while the answer to the same is on its way gets that answer", async () => {
  const [press, done] = [single(), []]
  const call = () => new Promise(resolve => done.push(resolve))
  const [one, again, other] = [press({ name: "a" }, call), press({ name: "a" }, call), press({ name: "b" }, call)]
  assert.equal(done.length, 2)
  assert.equal(one, again)
  assert.notEqual(one, other)
  done[0]({ ok: false })
  assert.deepEqual(await again, { ok: false })
  void press({ name: "a" }, call)
  assert.equal(done.length, 3)
})
