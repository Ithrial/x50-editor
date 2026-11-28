import raw from '../generated/effects.json';

/** One bit-slice of a parameter. Parts are ordered most-significant first and may sit in different bytes. */
export interface Part { ofs: number; bits: [number, number] } // bits = [highBit, lowBit] as printed in midifx.txt

export interface EffectParam {
  ofs: number; name: string; sub: number; lo: number; hi: number; signed: boolean; text: string; width: number;
  bits?: [number, number]; parts?: Part[]; dmod?: boolean; errata?: boolean;
}
export interface EffectDef { id: number; name: string; params: EffectParam[]; sharesWith?: number }

export const EFFECTS = raw.effects as unknown as Record<string, EffectDef>;
export const DMOD_SOURCES = raw.dmodSources as unknown as Record<string, string>;
export const EFFECT_ERRATA = raw.errata as { effect: number; param: string; why: string }[];

export const EFFECT_COUNT = 89; // X50/microX: 1..89 (0 = No Effect)

/** The three effect slots present in program / combination / multi dumps (identical offsets in all three). */
export const FX_SLOTS = {
  ifx:  { label: 'Insert FX', base: 16, typeByte: 32, blockPara: 0x1f, typePara: [0x1e, 0x00] as const, onPara: [0x1e, 0x01] as const },
  mfx1: { label: 'Master FX 1', base: 40, typeByte: 56, blockPara: 0x21, typePara: [0x20, 0x00] as const, onPara: [0x20, 0x02] as const },
  mfx2: { label: 'Master FX 2', base: 60, typeByte: 76, blockPara: 0x22, typePara: [0x20, 0x01] as const, onPara: [0x20, 0x03] as const },
} as const;
export type FxSlot = keyof typeof FX_SLOTS;

export function effectName(id: number): string {
  return id === 0 ? 'No Effect' : EFFECTS[String(id)]?.name ?? `Unknown (${id})`;
}
export function effectOptions(): [number, string][] {
  return Array.from({ length: EFFECT_COUNT + 1 }, (_, i) => [i, effectName(i)] as [number, string]);
}
export function getEffect(id: number): EffectDef | undefined {
  return EFFECTS[String(id)];
}

const partsOf = (p: EffectParam): Part[] => p.parts ?? [{ ofs: p.ofs, bits: p.bits ?? [7, 0] }];

/** Smallest legal value. Korg prints a signed range as the two's-complement image of its minimum:
 *  2-digit hex (e.g. D8 = -40) is an 8-bit image, 3-digit hex (e.g. 106 = -250) a 9-bit image. */
export function paramMin(p: EffectParam): number {
  if (!p.signed) return p.lo;
  return p.lo >= 256 ? p.lo - 512 : p.lo - 256;
}
export const paramMax = (p: EffectParam): number => p.hi;

/** Read a parameter from the 16-byte effect block that starts at `base` in an unpacked dump. */
export function readEffectParam(buf: Uint8Array, base: number, p: EffectParam): number {
  let v = 0;
  for (const pt of partsOf(p)) {
    const [hi, lo] = pt.bits;
    const w = hi - lo + 1;
    v = v * 2 ** w + ((buf[base + pt.ofs]! >> lo) & ((1 << w) - 1));
  }
  return p.signed && v >= 2 ** (p.width - 1) ? v - 2 ** p.width : v;
}

/** Write a parameter, touching only its own bits (neighbouring fields in shared bytes are preserved). */
export function writeEffectParam(buf: Uint8Array, base: number, p: EffectParam, value: number): void {
  if (!Number.isInteger(value) || value < paramMin(p) || value > paramMax(p)) {
    throw new RangeError(`${p.name}: ${value} outside ${paramMin(p)}..${paramMax(p)}`);
  }
  let u = value < 0 ? value + 2 ** p.width : value;
  const parts = partsOf(p);
  for (let i = parts.length - 1; i >= 0; i--) {   // fill from the least-significant part
    const [hi, lo] = parts[i]!.bits;
    const w = hi - lo + 1;
    const mask = ((1 << w) - 1) << lo;
    const idx = base + parts[i]!.ofs;
    buf[idx] = (buf[idx]! & ~mask) | (((u % 2 ** w) << lo) & mask);
    u = Math.floor(u / 2 ** w);
  }
}

/** Current effect id and definition for a slot in an unpacked dump. */
export function slotEffect(buf: Uint8Array, slot: FxSlot): { id: number; def?: EffectDef } {
  const id = buf[FX_SLOTS[slot].typeByte]!;
  return { id, def: getEffect(id) };
}
