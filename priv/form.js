import * as R from "./runtime.js"

const blank = (f, v) => v == null || (f.type === "string" ? typeof v === "string" && !f.allow_empty && R.string_trim_1(v) === "" : v === "" && f.type !== "any" && f.type !== "list")

const length = { graphemes: R.string_length_1, codepoints: v => [...v].length, bytes: v => new TextEncoder().encode(v).length }

const number = (v, shape) => typeof v === "number" ? v : typeof v === "string" && shape.test(v) ? Number(v) : NaN

/** Why the server will refuse the value, or null. A code, not a text. */
export function problem(f, value) {
  if (blank(f, value)) return f.nullable ? null : "required"
  let v = value
  if (f.type === "string") {
    if (typeof v !== "string") return "invalid"
    if (f.trim) v = R.string_trim_1(v)
    const n = length[f.count](v)
    if (n < f.min_length) return "too_short"
    if (n > f.max_length) return "too_long"
  }
  if (f.type === "integer" || f.type === "float") {
    v = f.type === "integer" ? number(v, /^[+-]?\d+$/) : number(v, /^[+-]?\d+(\.\d+)?([eE][+-]?\d+)?$/)
    if (f.type === "integer" ? !Number.isInteger(v) : !Number.isFinite(v)) return "invalid"
    if (v < f.min || v <= f.greater_than) return "too_small"
    if (v > f.max || v >= f.less_than) return "too_big"
  }
  if (f.type === "boolean" && ![true, false, "true", "false", "1", "0"].includes(v)) return "invalid"
  if (f.type === "list") {
    if (!Array.isArray(v)) return "invalid"
    if (v.length < f.min_length) return "too_short"
    if (v.length > f.max_length) return "too_long"
    if (v.some(x => problem(f.items, x))) return "invalid"
  }
  if (f.one_of && !f.one_of.includes(v)) return "not_allowed"
  if (f.match?.some(([s, flags, mode]) => !R.regex_match_2(R.regex(s, flags, mode), v))) return "no_match"
  return null
}

/** The problems of a form by field. Pass `true` to skip the fields not filled in yet (an edit). */
export function check(form, values, partial = false) {
  const out = {}
  for (const name in form) {
    if (values[name] === undefined && (partial || !form[name].required)) continue
    const p = problem(form[name], values[name])
    if (p) out[name] = p
  }
  return out
}
