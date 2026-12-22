// Plain JS values <-> the terms the compiled Elixir functions work on.
import * as R from "./runtime.js"

const json = v =>
  typeof v === "number" ? (Number.isInteger(v) ? v : R.F(v))
  : Array.isArray(v) ? R.list(v.map(json))
  : v && typeof v === "object" ? R.map(Object.entries(v).map(([k, x]) => [k, json(x)]))
  : (v ?? null)

const ints = { integer: -Infinity, non_neg_integer: 0, pos_integer: 1 }
const isMap = v => v !== null && typeof v === "object" && !Array.isArray(v)

/** Does a plain value fit the codec? Picks the member of a union and guards the arguments. */
function fits(c, v) {
  if (typeof c === "string") {
    if (c === "json") return true
    if (c === "null") return v == null
    if (c === "neg_integer") return Number.isSafeInteger(v) && v < 0
    if (c in ints) return Number.isSafeInteger(v) && v >= ints[c]
    if (c === "float" || c === "number") return Number.isFinite(v)
    if (c === "boolean") return typeof v === "boolean"
    if (c === "date") return typeof v === "string" && R.date(v) !== null
    return typeof v === "string"
  }
  const [kind, a, b] = c
  if (kind === "is" || kind === "atom") return v === a
  if (kind === "range") return Number.isSafeInteger(v) && v >= a && v <= b
  if (kind === "union") return c.slice(1).some(m => fits(m, v))
  if (kind === "list") return Array.isArray(v) && v.every(x => fits(a, x))
  if (kind === "tuple") return Array.isArray(v) && v.length === c.length - 1 && v.every((x, i) => fits(c[i + 1], x))
  if (kind === "record") return isMap(v) && Object.entries(v).every(([k, x]) => fits(a, k) && fits(b, x))
  return isMap(v) && b.every(([k, required, t]) => (v[k] === undefined && !required) || fits(t, v[k]))
}

function dec(c, v) {
  if (typeof c === "string") {
    if (c === "json" || c === "number") return json(v)
    if (c === "float") return R.F(v)
    if (c === "atom") return R.A(v)
    if (c === "date") return R.date(v)
    return v ?? null
  }
  const [kind, a, b] = c
  if (kind === "is") return v
  if (kind === "atom") return R.A(v)
  if (kind === "range") return v
  if (kind === "union") return dec(c.slice(1).find(m => fits(m, v)), v)
  if (kind === "list") return R.list(v.map(x => dec(a, x)))
  if (kind === "tuple") return new R.T(v.map((x, i) => dec(c[i + 1], x)))
  if (kind === "record") return R.map(Object.entries(v).map(([k, x]) => [dec(a, k), dec(b, x)]))
  const pairs = b.filter(([k, required]) => required || v[k] !== undefined).map(([k, , t]) => [R.A(k), dec(t, v[k])])
  return R.map(a ? [[R.A("__struct__"), R.A(a)], ...pairs] : pairs)
}

function enc(x) {
  if (x === null || typeof x !== "object") return x
  if (x instanceof R.Fl) return x.v
  if (x instanceof R.M) {
    const date = R.undate(x)
    if (date !== null) return date
    return Object.fromEntries([...x.m.values()].filter(([k]) => k !== R.A("__struct__")).map(([k, v]) => [typeof k === "object" && k !== null ? k.n : String(k), enc(v)]))
  }
  if (x instanceof R.T) return x.a.map(enc)
  if (x === R.NIL || x instanceof R.C) return R.arr(x).map(enc)
  return x.n
}

/** A compiled function as a plain JS one. Throws TypeError on an argument its @spec forbids. */
export const wrap = (name, fn, codecs) => (...args) => {
  codecs.forEach((c, i) => {
    if (!fits(c, args[i])) throw new TypeError(name + ": argument " + (i + 1) + " does not fit the @spec: " + JSON.stringify(args[i]))
  })
  return enc(fn(...codecs.map((c, i) => dec(c, args[i]))))
}
