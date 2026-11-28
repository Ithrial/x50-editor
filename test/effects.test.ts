import { describe, expect, it } from 'vitest';
import { EFFECTS, EFFECT_COUNT, EFFECT_ERRATA, effectName, effectOptions, getEffect, paramMax, paramMin, readEffectParam, writeEffectParam, type EffectParam } from '../src/core/effects';

const defs = Object.values(EFFECTS);

describe('effect tables (midifx.txt)', () => {
  it('cover every X50 effect id 1..89', () => {
    for (let i = 1; i <= EFFECT_COUNT; i++) expect(getEffect(i), `effect ${i}`).toBeDefined();
    expect(effectOptions()).toHaveLength(90);
    expect(effectName(0)).toBe('No Effect');
    expect(effectName(89)).toBe('Reverb - Gate');
  });
  it('shared-table reverbs resolve to the same parameters', () => {
    expect(getEffect(53)!.params).toEqual(getEffect(52)!.params);
    expect(getEffect(57)!.sharesWith).toBe(56);
  });
  it('records the one documented erratum', () => {
    expect(EFFECT_ERRATA).toHaveLength(1);
    expect(EFFECT_ERRATA[0]).toMatchObject({ effect: 14, param: 'Sampling Freq: Amt' });
  });
  it('every parameter lies inside its effect block and no two share a bit', () => {
    for (const e of defs) {
      const used = new Map<number, number>();
      for (const p of e.params) {
        for (const pt of p.parts ?? [{ ofs: p.ofs, bits: p.bits ?? [7, 0] as [number, number] }]) {
          expect(pt.ofs, `${e.name}/${p.name}`).toBeLessThan(16);
          const [hi, lo] = pt.bits;
          const m = ((1 << (hi - lo + 1)) - 1) << lo;
          expect((used.get(pt.ofs) ?? 0) & m, `${e.id} ${e.name}: ${p.name} overlaps at byte ${pt.ofs}`).toBe(0);
          used.set(pt.ofs, (used.get(pt.ofs) ?? 0) | m);
        }
      }
    }
  });
  it('declared range fits the bit width of every parameter', () => {
    for (const e of defs) for (const p of e.params) {
      const span = paramMax(p) - paramMin(p);
      expect(span, `${e.name}/${p.name}`).toBeLessThan(2 ** p.width);
    }
  });
  it('sub ids are unique within an effect', () => {
    for (const e of defs) {
      const subs = e.params.map((p) => p.sub);
      expect(new Set(subs).size, e.name).toBe(subs.length);
    }
  });
});

describe('effect parameter read/write', () => {
  it('round-trips min, max, and a mid value of every parameter without disturbing other bits', () => {
    for (const e of defs) {
      for (const p of e.params as EffectParam[]) {
        const lo = paramMin(p), hi = paramMax(p);
        for (const v of [lo, hi, Math.trunc((lo + hi) / 2) + 0, 0 >= lo && 0 <= hi ? 0 : lo]) {
          const buf = Uint8Array.from({ length: 80 }, (_, i) => (i * 53 + 17) & 0xff);
          const before = buf.slice();
          writeEffectParam(buf, 16, p, v);
          expect(readEffectParam(buf, 16, p), `${e.name}/${p.name}=${v}`).toBe(v);
          // only this parameter's own bits may change
          const mine = new Map<number, number>();
          for (const pt of p.parts ?? [{ ofs: p.ofs, bits: p.bits ?? [7, 0] as [number, number] }]) {
            const [h, l] = pt.bits; mine.set(16 + pt.ofs, ((1 << (h - l + 1)) - 1) << l);
          }
          for (let i = 0; i < buf.length; i++) expect((buf[i]! ^ before[i]!) & ~(mine.get(i) ?? 0) & 0xff, `${e.name}/${p.name} clobbered byte ${i}`).toBe(0);
        }
      }
    }
  });
  it('rejects out-of-range writes', () => {
    const p = getEffect(1)!.params.find((x) => x.name === 'Wet/Dry')!;
    expect(() => writeEffectParam(new Uint8Array(80), 16, p, 101)).toThrow(RangeError);
  });
  it('handles a 9-bit signed value spread across two bytes (L Delay: Adjust)', () => {
    const p = getEffect(50)!.params.find((x) => x.name === 'L Delay: Adjust [%]')!;
    expect(paramMin(p)).toBe(-250);
    const buf = new Uint8Array(80);
    writeEffectParam(buf, 0, p, -250);
    expect(readEffectParam(buf, 0, p)).toBe(-250);
    expect(buf[10]).toBe(0x83); expect(buf[11]! & 0x80).toBe(0); // 0x106 = 1_0000_0110 -> 0x83, then bit7 = 0
  });
});
