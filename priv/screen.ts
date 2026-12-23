// The page's side of a screen: its data, its acts, the last refusal.
//
//   const { data, act, error } = useScreen(teamsLive, props)
//   await act.set_lead({ id, lead: true })
import { computed, nextTick, onBeforeUnmount, onMounted, reactive, ref, shallowReactive, shallowRef, watch, type Ref } from "vue"
import { useLiveEvent, useLiveVue, type UploadConfig, type UploadEntry } from "live_vue"
import {
  answered,
  blank,
  changed,
  clash,
  copy,
  created,
  filled,
  follow as followStart,
  keep,
  merge,
  open,
  refill,
  restore,
  send,
  single,
  take,
  type Edit,
  type New,
} from "./edit"
import { check, type Field, type Problem } from "./form"

/** `field`: the input that the error is about, when it is about one */
export type Refusal = { ok: false; code: string; error: string; field?: string }
export type Reply<T> = { ok: true; data: T } | Refusal
type Acts = Record<string, { input: object; data: unknown; fields?: string }>
type Form = Record<string, Field & Record<string, unknown>>

type ActSpec = {
  /** shown before the answer: an update puts its input into the record, a destroy takes it out */
  instant?: "update" | "destroy"
  /** kept and repeated until the server answers; it is carried out once */
  once?: boolean
  /** runs beside the screen; its answer comes as an event, it can be cancelled */
  later?: boolean
  /** an update: a field that is not given stays as it is */
  partial?: boolean
  /** those of its inputs that `useEdit` compares with the record */
  fields?: string[]
  form: Form
}
export type ScreenSpec<A extends Acts, S extends object, R extends string = never, Q extends object = object> = {
  name: string
  acts: { [K in keyof A]: ActSpec }
  /** only types: the state, the runs that the page may stop, and ask for with which options */
  state?: S
  stops?: R
  asks?: Q
}

type Options = { cancel?: AbortSignal; quiet?: boolean }

/** `F`: the inputs that are fields of the record and can be compared with it */
export type Act<I, T, F extends string = never> = {
  /**
   * `quiet`: a refusal does not go to `error`, the caller shows it itself. `was`: what a field was on
   * the page, one value or more; where the database holds another, the act is refused as `conflict`
   * (`useEdit` gives it).
   */
  (input: I, options?: Options & { was?: { [K in F]?: unknown[] } }): Promise<Reply<T>>
  fields: readonly F[]
  /** what the server would refuse, by field, as a code; it checks again itself */
  problems(input: { [K in keyof I]?: I[K] | null }): { [K in keyof I]?: Problem }
  /** refused after a reload, so nobody awaits it: `useEdit` and `useNew` put it back into their form */
  left: Left[]
}
type FieldsOf<A> = A extends { fields: infer F extends string } ? F : never
type Was = Record<string, unknown[]>
type Left = { input: Record<string, unknown>; was?: Was; reply: Refusal }
type Kept = { id: string; who: string | null; name: string; input: object; was?: Was; till: number; tries: number }
type Shown = { id: string; kind: "update" | "destroy"; input: Record<string, unknown> }

/**
 * An act that waits longer than this for a connection or a reload is refused in words: the record
 * may have been changed by another person since, and nothing here can tell.
 */
const TTL = 60_000
/** An answer that takes longer is asked for again; the same number, so nothing happens twice. */
const WAIT = 5_000
const RETRY = 700
/** Sent this many times with no answer: the act brings the server down, ask for a refusal. */
const TRIES = 20
/** A `later` act with no answer for this long is given up. */
const LONG = 10 * 60_000

const words = {
  offline: "No connection. Try again.",
  lost: "The connection was lost before the answer. Check whether it was done.",
  refused: "Not done. Reload the page and try again.",
}
/** The words for a call that the server did not answer in words. */
export const setWords = (given: Partial<typeof words>) => Object.assign(words, given)

/** The acts that a mounted component answers for, and what makes the others take over the rest. */
const owned = new Set<string>()
const mounted = new Set<() => void>()

/** The refusal of a call that failed on its way: "offline" only when the server has not seen it. */
const unsent = (e: unknown) => /not connected|no connection/i.test(String(e))
const failed = (e?: unknown): Refusal =>
  unsent(e) ? { ok: false, code: "offline", error: words.offline } : { ok: false, code: "lost", error: words.lost }

/**
 * `after`: what the page does with a success. An act kept over a lost connection or a reload is
 * answered to a page mounted anew, where nobody awaits the call any more; `after` runs there too.
 */
export function useScreen<P extends object, A extends Acts, S extends object, R extends string = never, Q extends object = object>(
  spec: ScreenSpec<A, S, R, Q>,
  props: P,
  after: { [K in keyof A]?: (data: A[K]["data"], input: A[K]["input"]) => void } = {},
) {
  const live = useLiveVue()
  const error: Ref<string | null> = ref(null)
  const pending = reactive({}) as Partial<Record<keyof A, boolean>>
  const count: Record<string, number> = {}
  /** what came first: the acts by their ids, and the last refusal shown */
  let clock = 0
  let told = 0
  const since = new Map<string, number>()
  const shown = shallowRef<Shown[]>([])
  const waiting = new Map<string, { name: string; input: object; quiet?: boolean; resolve: (reply: Reply<unknown>) => void }>()
  const push = (payload: object) => live.pushEvent("ash", payload) as Promise<any>

  /** The props with what the person has just done and the server has not answered yet. */
  const data = new Proxy({} as P, {
    get: (_, key) => shown.value.reduce((value, s) => mend(value, s), Reflect.get(props, key) as unknown),
    has: (_, key) => key in props,
  })

  function tell(text: string) {
    error.value = text
    told = ++clock
  }

  // ---- acts kept until they are answered ----
  //
  // All are sent at once: after the page is left nothing can be sent, its channel is closed, but
  // what was sent before is carried out, in order (unless the next screen is joined in the same
  // instant: Phoenix then ends this one at once). Only after a failure they go one by one.

  const key = `ash:${spec.name}`
  let queue: Kept[] = []
  /** sent over this connection, not answered yet */
  const flying = new Set<string>()
  /** whose page it is: `<meta name="ash-who">`, or the server's word */
  let who: string | null = null
  /** `who` is known; after a lost connection it is asked again: the screen is loaded, takes acts */
  let ready = false
  let asking = false
  /** the number of the connection */
  let round = 0
  let closed = false
  let timer: ReturnType<typeof setTimeout> | undefined

  function kept(): Kept[] {
    try {
      return JSON.parse(sessionStorage.getItem(key) ?? "[]") as Kept[]
    } catch {
      return []
    }
  }

  /** The storage is shared by the components of the screen: each changes only its own acts. */
  function store(change: (acts: Kept[]) => Kept[]) {
    try {
      const acts = change(kept())
      if (acts.length) sessionStorage.setItem(key, JSON.stringify(acts))
      else sessionStorage.removeItem(key)
    } catch {
      // no storage: the queue lives as long as the page
    }
  }
  const keep = (act: Kept) =>
    store(acts => (acts.some(a => a.id === act.id) ? acts.map(a => (a.id === act.id ? act : a)) : [...acts, act]))
  const forget = (id: string) => store(acts => acts.filter(a => a.id !== id))

  const answerOf = (payload: object) =>
    Promise.race([push(payload), new Promise<null>(resolve => setTimeout(() => resolve(null), WAIT))])

  function again() {
    clearTimeout(timer)
    timer = setTimeout(() => void send(), RETRY)
  }

  async function send(): Promise<void> {
    clearTimeout(timer)
    if (closed || asking || !queue.length) return
    if (!ready) {
      const asked = round
      asking = true
      const answer = (await answerOf({ who: true }).catch(() => null)) as { who?: string } | null
      if (closed || asked !== round) return
      asking = false
      if (!answer?.who) return again()
      who = answer.who
      ready = true
      show()
    }
    const first = queue[0]
    if (!first) return
    const repeated = first.tries > (flying.has(first.id) ? 1 : 0)
    for (const act of repeated ? [first] : [...queue]) if (!flying.has(act.id)) void fly(act)
  }

  async function fly(act: Kept) {
    const sent = round
    const left = act.tries < TRIES ? Math.max(0, act.till - Date.now()) : 0
    act.who ??= who
    act.tries++
    flying.add(act.id)
    keep(act)
    const answer = (await answerOf({ act: act.name, input: act.input, was: act.was, once: { id: act.id, left, who: act.who } }).catch(e => {
      if (unsent(e)) act.tries--
      return null
    })) as Reply<unknown> | null
    if (closed || sent !== round) return
    flying.delete(act.id)
    if (typeof answer?.ok !== "boolean" || (!answer.ok && answer.code === "loading")) {
      keep(act)
      return again()
    }
    queue = queue.filter(a => a !== act)
    owned.delete(act.id)
    forget(act.id)
    settle(act.name, act.id, act.input, answer, act.was)
    void send()
  }

  /** Takes over what a reload, or a component that is gone, left unanswered. */
  let hidden: Kept[] = []
  function take() {
    const left = kept().filter(a => !owned.has(a.id))
    if (!left.length) return
    // also an act that this page no longer has, after a deploy: the server refuses it in words
    const mine = left.filter(a => a.who !== null)
    for (const a of mine) since.set(a.id, ++clock)
    for (const a of left) if (!mine.includes(a)) forget(a.id)
    // nobody knows whose it is: not sent, and not in silence
    if (left.some(a => a.who === null)) tell(words.offline)
    for (const a of mine) owned.add(a.id)
    queue = [...mine, ...queue]
    hidden.push(...mine)
    show()
    void send()
  }

  /** An act taken over is shown to its own person only; another's waits in the tab until they are back. */
  function show() {
    if (who === null) return
    const others = queue.filter(a => a.who !== null && a.who !== who)
    queue = queue.filter(a => !others.includes(a))
    for (const a of others) {
      owned.delete(a.id)
      finish(a.id, { ok: false, code: "cancelled", error: "" })
    }
    for (const a of hidden) if (a.who === who) begin(a.name, a.id, a.input)
    hidden = []
  }

  /** The connection is gone, and with it every answer that was on its way. */
  function broken(event: Event) {
    if ((event as CustomEvent<{ kind?: string } | null>).detail?.kind !== "error") return
    round++
    ready = asking = false
    flying.clear()
    for (const [id, { name }] of [...waiting]) if (!spec.acts[name].once) finish(id, failed())
    again()
  }

  // ---- calls ----

  function begin(name: string, id: string, input: object) {
    if (!since.has(id)) since.set(id, ++clock)
    count[name] = (count[name] ?? 0) + 1
    ;(pending as Record<string, boolean>)[name] = true
    const kind = spec.acts[name]?.instant
    if (kind) shown.value = [...shown.value, { id, kind, input: input as Record<string, unknown> }]
  }

  function settle(name: string, id: string, input: object, reply: Reply<unknown>, was?: Was) {
    const begun = since.get(id) ?? 0
    since.delete(id)
    count[name]--
    ;(pending as Record<string, boolean>)[name] = count[name] > 0
    if (shown.value.some(s => s.id === id)) shown.value = shown.value.filter(s => s.id !== id)
    if (reply.ok) {
      // a refusal that came while this act was on its way has not been read yet
      if (told < begun) error.value = null
      after[name]?.(reply.data, input)
    } else if (reply.code !== "cancelled") {
      if (!waiting.get(id)?.quiet) tell(reply.error || words.refused)
      if (!waiting.has(id)) (act as Record<string, { left: Left[] }>)[name]?.left.push({ input: input as Left["input"], was, reply })
    }
    waiting.get(id)?.resolve(reply)
    waiting.delete(id)
  }

  function finish(id: string, reply: Reply<unknown>) {
    const act = waiting.get(id)
    if (act) settle(act.name, id, act.input, reply)
  }

  function call(name: string, input: object, { cancel, quiet, was }: Options & { was?: Was } = {}): Promise<Reply<unknown>> {
    const id = crypto.randomUUID()
    const result = new Promise<Reply<unknown>>(resolve => waiting.set(id, { name, input, quiet, resolve }))
    begin(name, id, input)
    if (spec.acts[name].once) {
      const act = { id, who, name, input, was, till: Date.now() + TTL, tries: 0 }
      owned.add(id)
      queue.push(act)
      keep(act)
      void send()
      return result
    }
    cancel?.addEventListener("abort", () => void push({ cancel: id }).catch(() => null))
    push({ act: name, input, was, id })
      .catch(failed)
      .then((reply: (Reply<unknown> & { later?: string }) | null) => {
        // no answer comes with `push_navigate`: the act is done, the page is being left
        if (!reply) return
        if (reply.later) setTimeout(() => finish(id, failed()), LONG)
        else finish(id, reply)
      })
    return result
  }

  useLiveEvent<{ id: string; reply: Reply<unknown> }>("ash:done", ({ id, reply }) => finish(id, reply))

  const act = Object.fromEntries(
    Object.keys(spec.acts).map(name => {
      const { form, partial, fields = [] } = spec.acts[name]
      const run = (input: object, options?: Options) => call(name, input, options)
      return [name, Object.assign(run, { fields, left: shallowReactive<Left[]>([]), problems: (input: object) => check(form, input, partial) })]
    }),
  ) as unknown as { [K in keyof A]: Act<A[K]["input"], A[K]["data"], FieldsOf<A[K]>> }

  /** The screen's own state: the data that reads it comes back with the answer. */
  const set = (state: Partial<S>) => push({ set: state }).catch(failed) as Promise<{ ok: boolean }>

  /** Stops a run that the screen declares with `:stop`: the entry `key`, or all of them. */
  const stop = (run: R, key?: string) =>
    push({ part: run, stop: key === undefined ? true : [key] }).catch(failed) as Promise<{ ok: boolean }>

  /** Starts entries of a run that the screen declares with `:ask`; what comes is in its data. */
  const ask = <K extends keyof Q & string>(run: K, keys: string[], options?: Q[K]) =>
    push({ part: run, ask: keys, with: options ?? {} }).catch(failed) as Promise<{ ok: true } | Refusal>

  onMounted(() => {
    who = document.querySelector<HTMLMetaElement>('meta[name="ash-who"]')?.content || null
    // known from the page: the first act goes at once, a page that is left cannot send it later
    ready = who !== null
    window.addEventListener("phx:page-loading-start", broken)
    mounted.add(take)
    take()
  })
  onBeforeUnmount(() => {
    closed = true
    clearTimeout(timer)
    window.removeEventListener("phx:page-loading-start", broken)
    mounted.delete(take)
    for (const a of queue) owned.delete(a.id)
    for (const other of mounted) other()
  })

  return { data, act, set, stop, ask, error, pending }
}

type NotCompared = "not in this form: an argument, a map, or a field that the record of the page lacks; give it to save({ ... })"
type Compares<F> = [F] extends [never]
  ? { "this act has no field to compare with the record: call it as act.name(input)": never }
  : unknown
type Rest<I, R, F extends string> = Omit<I, "id" | (F & keyof R)>
type Draft<I, R, F extends string> = { [K in F & keyof I & keyof R]: Required<I>[K] } & {
  [K in Exclude<keyof Rest<I, R, F>, "id">]?: NotCompared
}

/**
 * A form that edits a record of `data`, which others may be editing too:
 *
 *   const form = useEdit(act.rename_team, () => data.teams.find(t => t.id === openId.value))
 *   <input v-model="form.draft.name" />   await form.save()
 *
 * It sends the fields that the person has changed, with what they were. A field changed by another
 * person meanwhile is not written over: the save is refused with the code `conflict`, what the
 * person wrote stays, and `form.clash.name` has the other's value (`theirs`), as soon as the data has
 * it. A field that nobody has touched here follows the data.
 */
export function useEdit<
  I extends { id: string },
  T,
  F extends string,
  R extends { id: string } & { [K in F & keyof I]?: Required<I>[K] },
>(act: Act<I, T, F> & Compares<F>, record: () => R | null | undefined) {
  const edit = ref<Edit | null>(null)

  /** the fields of the record one by one: one that is mended in place is seen too */
  function seen() {
    const now = record() as Record<string, unknown> | null | undefined
    if (!now) return null
    return { id: now.id as string, values: Object.fromEntries(act.fields.filter(f => f in now).map(f => [f, copy(now[f])])) }
  }

  function follow(now: ReturnType<typeof seen>) {
    if (!now) {
      if (edit.value) edit.value.gone = true
    } else if (edit.value?.id === now.id) merge(edit.value, now.values)
    else edit.value = open(now.id, now.values)
  }
  watch(seen, follow, { immediate: true })
  watch(
    () => [edit.value?.id, act.left.length],
    () => {
      const now = edit.value
      const back = now ? act.left.filter(l => l.input.id === now.id) : []
      for (const l of back) {
        restore(now!, l.input, l.was, l.reply)
        act.left.splice(act.left.indexOf(l), 1)
      }
    },
    { immediate: true },
  )

  async function save(
    ...[rest, options]: object extends Rest<I, R, F> ? [rest?: Rest<I, R, F>, options?: Options] : [rest: Rest<I, R, F>, options?: Options]
  ): Promise<Reply<T>> {
    const saved = edit.value
    if (!saved) return { ok: false, code: "gone", error: words.refused }
    const { input, was, sent } = send(saved)
    const reply = await act({ ...rest, ...input, id: saved.id } as unknown as I, { ...options, was } as Options)
    answered(saved, sent, reply)
    // the data that came with the answer
    await nextTick()
    if (edit.value === saved) follow(seen())
    return reply
  }

  const on = (does: (edit: Edit, field: string) => void) => (field: F & keyof R) => {
    if (edit.value) does(edit.value, field)
  }

  return reactive({
    /** for `v-model`; empty until there is a record */
    draft: computed(() => (edit.value?.draft ?? {}) as Draft<I, R, F>),
    /** the names of the fields that the person has changed */
    changed: computed(() => (edit.value ? changed(edit.value) : []) as (F & keyof R)[]),
    /** the changed fields that another person has changed too: `{ theirs }`, what stands there now */
    clash: computed(() => (edit.value ? clash(edit.value) : {}) as { [K in F & keyof R]?: { theirs: R[K] } }),
    /** there was a record and it is no longer in the data */
    gone: computed(() => edit.value?.gone ?? false),
    /** `rest`: the inputs that are not in the form; they are sent as they are */
    save,
    /** mine stays: the next save writes it over theirs */
    keep: on(keep),
    /** theirs goes into the form */
    take: on(take),
    /** what the person has changed is dropped */
    reset() {
      const now = seen()
      edit.value = now && open(now.id, now.values)
    },
  })
}

/** `const` of `useNew` keeps "draft" from becoming a string, and makes the lists readonly */
type Loose<T> = T extends readonly (infer X)[] ? readonly Loose<X>[] : T extends object ? { readonly [K in keyof T]: Loose<T[K]> } : T
type Starts<D, I> = { [K in keyof D]: K extends keyof I ? Loose<I[K]> | null : "not an input of this act" }
type NewDraft<D, I> = { [K in keyof D & keyof I]: Required<I>[K] | Extract<D[K], null> }
type NotStarted<D, I> = Omit<I, keyof D>

/**
 * A form for a new record. The function gives what stands in it at the start:
 *
 *   const form = useNew(act.create_team, () => ({ name: "", lead: false }))
 *   <input v-model="form.draft.name" />   await form.save()
 *
 * After a success a field goes back to its start, unless the person has changed it since it was sent:
 * the next record may be typed before the answer. After a refusal everything stays. The same sent
 * again before the answer is one record. An input that is not in the form is given to `save`; null
 * stands for what is not chosen yet.
 */
export function useNew<I extends object, T, F extends string, const D extends Starts<D, I>>(
  act: Act<I, T, F>,
  start: () => D,
) {
  const form = ref<New>(blank(start()))
  const press = single()
  watch(start, now => followStart(form.value, now))
  watch(
    () => act.left.length,
    () => {
      const at = act.left.findIndex(l => refill(form.value, l.input))
      if (at >= 0) act.left.splice(at, 1)
    },
    { immediate: true },
  )

  function save(
    ...[rest, options]: object extends NotStarted<D, I> ? [rest?: NotStarted<D, I>, options?: Options] : [rest: NotStarted<D, I>, options?: Options]
  ): Promise<Reply<T>> {
    const sent = filled(form.value)
    return press([sent, rest], async () => {
      const reply = await act({ ...rest, ...sent } as unknown as I, options)
      if (reply.ok) created(form.value, sent, start())
      return reply
    })
  }

  return reactive({
    /** for `v-model` */
    draft: computed(() => form.value.draft as NewDraft<D, I>),
    /** `rest`: the inputs that are not in the form */
    save,
    /** what the person has written is dropped */
    reset() {
      form.value = blank(start())
    },
  })
}

/**
 * The file of an `upload` of the screen, whose input is `<AshLiveVue.Upload.input>` in its render:
 *
 *   const file = useUpload(() => props.upload)
 *   file.pick(); file.state.value; file.entry.value?.progress; file.cancel()
 */
export function useUpload(config: () => UploadConfig) {
  const live = useLiveVue()
  const entries = computed(() => config().entries)
  const entry = computed<UploadEntry | null>(() => entries.value[0] ?? null)
  return {
    entries,
    entry,
    /** nothing picked, on its way, ready for an act, or refused by the limits (`entry.errors`) */
    state: computed(() => uploadState(entry.value)),
    pick: () => document.querySelector<HTMLInputElement>(`input[data-phx-upload-ref="${CSS.escape(config().ref)}"]`)?.click(),
    /** takes the file off, also while it is being sent; without `ref` all of them */
    cancel: (ref?: string) =>
      (live.pushEvent("ash", { part: config().name, cancel: ref ?? true }) as Promise<any>).catch(failed) as Promise<{ ok: boolean }>,
  }
}

export function uploadState(entry: Pick<UploadEntry, "valid" | "errors" | "done"> | null): "none" | "sending" | "ready" | "refused" {
  if (entry === null) return "none"
  if (!entry.valid || entry.errors.length > 0) return "refused"
  return entry.done ? "ready" : "sending"
}

/** `value` with the record of an act changed or taken out; the same object where nothing changed. */
export function mend<T>(value: T, act: Pick<Shown, "kind" | "input">): T {
  if (Array.isArray(value)) {
    let same = true
    const next: unknown[] = []
    for (const item of value) {
      const gone = act.kind === "destroy" && item !== null && typeof item === "object" && item.id === act.input.id
      const mended = gone ? undefined : mend(item, act)
      if (gone || mended !== item) same = false
      if (!gone) next.push(mended)
    }
    return same ? value : (next as T)
  }
  if (value === null || typeof value !== "object") return value
  const record = value as Record<string, unknown>
  const next: Record<string, unknown> = {}
  let same = true
  for (const k of Object.keys(record)) {
    next[k] = mend(record[k], act)
    if (record.id === act.input.id && act.kind === "update" && k in act.input) next[k] = act.input[k]
    if (next[k] !== record[k]) same = false
  }
  return same ? value : (next as T)
}
