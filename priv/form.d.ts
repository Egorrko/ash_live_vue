export type Problem = "required" | "invalid" | "too_short" | "too_long" | "too_small" | "too_big" | "not_allowed" | "no_match"
export type Field = { readonly type: string; readonly required: boolean; readonly nullable: boolean }

/** Why the server will refuse the value, or null. A code, not a text. */
export function problem(field: Field, value: unknown): Problem | null
/** The problems of a form by field. Pass `true` to skip the fields not filled in yet (an edit). */
export function check<F extends Record<string, Field>>(form: F, values: { [K in keyof F]?: unknown }, partial?: boolean): { [K in keyof F]?: Problem }
