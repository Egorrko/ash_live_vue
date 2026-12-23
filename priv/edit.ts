// The memory of a form: what its person has seen, changed and sent. No Vue in here; `useEdit` and
// `useNew` of screen.ts feed it with the data of the screen.

type Values = Record<string, unknown>

export type Edit = {
  id: string
  /** what stands in the form */
  draft: Values
  /** what stood there before the person changed it: with this a field is sent */
  base: Values
  /** the record as the data of the screen had it last */
  live: Values
  /** sent and not known to be refused: the database may hold it already, it is no other's change */
  mine: Record<string, { n: number; value: unknown }[]>
  /** what the data had before a save that went through; until it moves on it is behind */
  behind: Values
  /** replaced knowingly, though the data shows no difference: sent without the value before */
  over: Record<string, boolean>
  /** the field of the last refusal: another's change that the data may not show */
  refused: string | null
  /** the record is no longer in the data */
  gone: boolean
  /** the saves on their way, and the number of the last one */
  flying: number
  n: number
}
export type Sent = { n: number; values: Values }

const isMap = (value: unknown): value is Values =>
  value !== null && typeof value === "object" && Object.getPrototypeOf(value) === Object.prototype

/** An array or a map of the draft is its own: the page changes it in place. */
export const copy = <T>(value: T): T =>
  Array.isArray(value)
    ? (value.map(copy) as T)
    : isMap(value)
      ? (Object.fromEntries(Object.entries(value).map(([k, v]) => [k, copy(v)])) as T)
      : value

/** An input that was cleared gives "", the record has null: the same to a person. */
const same = (a: unknown, b: unknown): boolean =>
  Array.isArray(a) && Array.isArray(b)
    ? a.length === b.length && a.every((item, i) => same(item, b[i]))
    : isMap(a) && isMap(b)
      ? Object.keys({ ...a, ...b }).every(k => same(a[k], b[k]))
      : String(a ?? "") === String(b ?? "")

const trimmed = (value: unknown) => (typeof value === "string" ? value.trim() : value)

export function open(id: string, values: Values): Edit {
  const draft: Values = {}
  for (const f of Object.keys(values)) draft[f] = copy(values[f])
  return { id, draft, base: { ...values }, live: { ...values }, mine: {}, behind: {}, over: {}, refused: null, gone: false, flying: 0, n: 0 }
}

export const changed = (edit: Edit): string[] => Object.keys(edit.base).filter(f => !same(edit.draft[f], edit.base[f]))

/** The data has changed: a field nobody has touched here follows it, a touched one stays. */
export function merge(edit: Edit, values: Values) {
  edit.gone = false
  // an `instant` act shows its own change; it may be taken back
  if (edit.flying > 0) return
  const touched = changed(edit)
  for (const f of Object.keys(values)) {
    const now = values[f]
    if (f in edit.behind) {
      if (same(now, edit.behind[f])) continue
      delete edit.behind[f]
    }
    if (!same(now, edit.live[f])) {
      delete edit.over[f]
      if (edit.refused === f) edit.refused = null
    }
    edit.live[f] = now
    if (!touched.includes(f)) {
      edit.base[f] = now
      if (!same(edit.draft[f], now)) edit.draft[f] = copy(now)
    } else if (
      same(now, edit.draft[f]) ||
      same(trimmed(now), trimmed(edit.base[f])) ||
      edit.mine[f]?.some(m => same(trimmed(m.value), trimmed(now)))
    )
      edit.base[f] = now
  }
}

/** The changed fields where another person has written something else since they were seen. */
export function clash(edit: Edit): Record<string, { theirs: unknown }> {
  const found: Record<string, { theirs: unknown }> = {}
  for (const f of changed(edit))
    if (!same(edit.live[f], edit.base[f]) || edit.refused === f) found[f] = { theirs: edit.live[f] }
  return found
}

/** What to send: the changed fields, and for each what it may have been. */
export function send(edit: Edit): { input: Values; was: Record<string, unknown[]>; sent: Sent } {
  const n = ++edit.n
  const input: Values = {}
  const was: Record<string, unknown[]> = {}
  edit.flying++
  for (const f of changed(edit)) {
    const mine = edit.mine[f] ?? []
    input[f] = copy(edit.draft[f])
    if (!edit.over[f]) was[f] = [edit.base[f], ...mine.map(m => m.value)]
    edit.mine[f] = [...mine, { n, value: input[f] }]
  }
  return { input, was, sent: { n, values: { ...input } } }
}

export function answered(edit: Edit, sent: Sent, reply: { ok: boolean; code?: string; field?: string }) {
  edit.flying--
  for (const f of Object.keys(sent.values)) {
    if (reply.ok) {
      edit.behind[f] = edit.live[f]
      edit.base[f] = edit.live[f] = sent.values[f]
      edit.mine[f] = edit.mine[f].filter(m => m.n > sent.n)
      delete edit.over[f]
    } else if (reply.code !== "lost" && reply.code !== "cancelled") {
      // those two may have been carried out all the same
      edit.mine[f] = edit.mine[f].filter(m => m.n !== sent.n)
    }
  }
  if (!reply.ok) edit.behind = {}
  edit.refused = !reply.ok && reply.code === "conflict" ? (reply.field ?? null) : null
}

/** Mine stays, and is written over theirs by the next save, if theirs is still what is seen now. */
export function keep(edit: Edit, f: string) {
  if (edit.refused === f && same(edit.live[f], edit.base[f])) edit.over[f] = true
  edit.base[f] = edit.live[f]
  if (edit.refused === f) edit.refused = null
}

/** Theirs goes into the form. */
export function take(edit: Edit, f: string) {
  edit.base[f] = edit.live[f]
  edit.draft[f] = copy(edit.live[f])
  if (edit.refused === f) edit.refused = null
}

/**
 * A save that was refused after its page had been reloaded: what it sent goes back into the form. A
 * field that the person has changed anew by then stays as it is.
 */
export function restore(
  edit: Edit,
  input: Values,
  was: Record<string, unknown[]> = {},
  reply: { ok: boolean; code?: string; field?: string },
) {
  const touched = changed(edit)
  for (const f of Object.keys(input)) {
    if (!(f in edit.base)) continue
    const before = was[f] ?? []
    // of several refused saves the last one is what the person wrote
    if (touched.includes(f) && !before.some(v => same(v, edit.draft[f]))) continue
    edit.draft[f] = copy(input[f])
    // the data has another's value: the form is told what the person had seen instead
    if (before.length && ![input[f], ...before].some(v => same(v, edit.live[f]))) edit.base[f] = before[0]
    else edit.base[f] = edit.live[f]
    if (reply.code === "conflict" && reply.field === f) edit.refused = f
  }
}

// ---- a new record ----

/** `start`: what stands in the form before the person has written anything */
export type New = { draft: Values; start: Values }

export const blank = (start: Values): New => ({ draft: copy(start), start: copy(start) })

/** What to send, apart from the draft, which may be changed before the answer. */
export const filled = (form: New): Values => copy({ ...form.draft })

/** The record is made: a field goes back to its start, unless it was changed after it was sent. */
export function created(form: New, sent: Values, start: Values) {
  for (const f of Object.keys(start)) {
    if (same(form.draft[f], sent[f])) form.draft[f] = copy(start[f])
  }
  form.start = copy(start)
}

/** The start has changed (another board is open): a field nobody has touched follows it. */
export function follow(form: New, start: Values) {
  for (const f of Object.keys(start)) if (same(form.draft[f], form.start[f])) form.draft[f] = copy(start[f])
  form.start = copy(start)
}

/**
 * What was refused after its page had been reloaded goes back into the form, if nothing is written
 * there yet. False: it does not, or it had an input that this form lacks, so it may be another's.
 */
export function refill(form: New, input: Values): boolean {
  const fields = Object.keys(form.draft)
  if (!Object.keys(input).every(f => fields.includes(f)) || !fields.every(f => same(form.draft[f], form.start[f]))) return false
  Object.assign(form.draft, copy({ ...input }))
  return true
}

/** The same again, while its answer is on its way, is one call: its answer is given to both. */
export function single() {
  const flying = new Map<string, Promise<unknown>>()
  return <T>(what: unknown, call: () => Promise<T>): Promise<T> => {
    const key = JSON.stringify(what)
    const first = flying.get(key) as Promise<T> | undefined
    if (first) return first
    const answer = call().finally(() => flying.delete(key))
    flying.set(key, answer)
    return answer
  }
}
