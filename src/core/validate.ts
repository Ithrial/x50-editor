import { getRaw, toSigned } from './fields';
import { SPEC, isParam, type ParamField } from './spec';
import { KIND_TABLE, type Patch } from './model';

/** Does a raw field value lie inside what the spec descriptor allows (including special values)? */
export function fieldValueOk(f: ParamField, raw: number): boolean {
  const u = f.ui;
  switch (u.type) {
    case 'enum': return u.options.some((o) => o[0] === raw);
    case 'num': case 'note': {
      const v = u.signed ? toSigned(raw, f.width) : raw;
      return (v >= u.min && v <= u.max) || ((u as { specials?: [number, string][] }).specials ?? []).some((s) => s[0] === raw);
    }
    case 'piecewise': {
      const v = u.signed ? toSigned(raw, f.width) : raw;
      return (v >= u.segments[0]![0]! && v <= u.segments.at(-1)![1]!) || (u.special ?? []).some((s) => s[0] === raw);
    }
    case 'raw': return raw >= u.min && raw <= u.max;
    case 'bitflags': return raw < 2 ** u.labels.length;
    case 'effectType': return raw <= u.max;
  }
}

export interface Violation { field: ParamField; raw: number }

/** Every parameter of `p` whose stored value the spec says is illegal. Empty for any patch the X50 itself produced. */
export function validatePatch(p: Patch): Violation[] {
  const out: Violation[] = [];
  for (const f of SPEC.tables[KIND_TABLE[p.kind]].fields) {
    if (!isParam(f)) continue;
    const raw = getRaw(p.data, f);
    if (!fieldValueOk(f, raw)) out.push({ field: f, raw });
  }
  return out;
}
