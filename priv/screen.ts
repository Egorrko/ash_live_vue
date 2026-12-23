// The page's side of a screen: its data, its acts, the last refusal.
//
//   const { data, act, error } = useScreen(teamsLive, props)
//   await act.set_lead({ id, lead: true })
import { computed, onBeforeUnmount, onMounted, reactive, ref, shallowRef, type Ref } from "vue"
import { useLiveEvent, useLiveVue, type UploadConfig, type UploadEntry } from "live_vue"
import { check, type Field, type Problem } from "./form"

/** `field`: the input that the error is about, when it is about one */
export type Refusal = { ok: false; code: string; error: string; field?: string }
export type Reply<T> = { ok: true; data: T } | Refusal
type Acts = Record<string, { input: object; data: unknown }>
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

export type Act<I, T> = {
  /** `quiet`: a refusal does not go to `error`, the caller shows it itself */
  (input: I, options?: Options): Promise<Reply<T>>
  /** what the server would refuse, by field, as a code; it checks again itself */
  problems(input: Partial<I>): { [K in keyof I]?: Problem }
}
type Kept = { id: string; who: string | null; name: string; input: object; till: number; tries: number }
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
  const shown = shallowRef<Shown[]>([])
  const waiting = new Map<string, { name: string; input: object; quiet?: boolean; resolve: (reply: Reply<unknown>) => void }>()
  const push = (payload: object) => live.pushEvent("ash", payload) as Promise<any>

  /** The props with what the person has just done and the server has not answered yet. */
  const data = new Proxy({} as P, {
    get: (_, key) => shown.value.reduce((value, s) => mend(value, s), Reflect.get(props, key) as unknown),
    has: (_, key) => key in props,
  })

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
    const answer = (await answerOf({ act: act.name, input: act.input, once: { id: act.id, left, who: act.who } }).catch(e => {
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
    // an act of another person is refused by the server; this one is not told about it
    if (act.who === who) settle(act.name, act.id, act.input, answer)
    void send()
  }

  /** Takes over what a reload, or a component that is gone, left unanswered. */
  let hidden: Kept[] = []
  function take() {
    const left = kept().filter(a => !owned.has(a.id))
    if (!left.length) return
    const mine = left.filter(a => a.name in spec.acts && a.who !== null)
    for (const a of left) if (!mine.includes(a)) forget(a.id)
    // nobody knows whose it is: not sent, and not in silence
    if (left.some(a => a.who === null)) error.value = words.offline
    for (const a of mine) owned.add(a.id)
    queue = [...mine, ...queue]
    hidden.push(...mine)
    show()
    void send()
  }

  /** An act taken over is shown to its own person only. */
  function show() {
    if (who === null) return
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
    count[name] = (count[name] ?? 0) + 1
    ;(pending as Record<string, boolean>)[name] = true
    const kind = spec.acts[name].instant
    if (kind) shown.value = [...shown.value, { id, kind, input: input as Record<string, unknown> }]
  }

  function settle(name: string, id: string, input: object, reply: Reply<unknown>) {
    count[name]--
    ;(pending as Record<string, boolean>)[name] = count[name] > 0
    if (shown.value.some(s => s.id === id)) shown.value = shown.value.filter(s => s.id !== id)
    if (reply.ok) {
      error.value = null
      after[name]?.(reply.data, input)
    } else if (reply.code !== "cancelled" && !waiting.get(id)?.quiet) error.value = reply.error || words.refused
    waiting.get(id)?.resolve(reply)
    waiting.delete(id)
  }

  function finish(id: string, reply: Reply<unknown>) {
    const act = waiting.get(id)
    if (act) settle(act.name, id, act.input, reply)
  }

  function call(name: string, input: object, { cancel, quiet }: Options = {}): Promise<Reply<unknown>> {
    const id = crypto.randomUUID()
    const result = new Promise<Reply<unknown>>(resolve => waiting.set(id, { name, input, quiet, resolve }))
    begin(name, id, input)
    if (spec.acts[name].once) {
      const act = { id, who, name, input, till: Date.now() + TTL, tries: 0 }
      owned.add(id)
      queue.push(act)
      keep(act)
      void send()
      return result
    }
    cancel?.addEventListener("abort", () => void push({ cancel: id }).catch(() => null))
    push({ act: name, input, id })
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
      const { form, partial } = spec.acts[name]
      const run = (input: object, options?: Options) => call(name, input, options)
      return [name, Object.assign(run, { problems: (input: object) => check(form, input, partial) })]
    }),
  ) as { [K in keyof A]: Act<A[K]["input"], A[K]["data"]> }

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
