import { describe, expect, it } from 'vitest';
import { SPEC, isParam, type ParamField, type TableName } from '../src/core/spec';
import { getRaw, setRaw, widthOf } from '../src/core/fields';

const TABLES = Object.keys(SPEC.tables) as TableName[];

describe('generated spec', () => {
  it('has the expected dump sizes', () => {
    expect(Object.fromEntries(TABLES.map((t) => [t, SPEC.tables[t].size]))).toEqual({
      program: 444, combination: 544, multi: 1220, global: 850, drumkit: 4112, arp_pattern: 320, ext_control: 40,
    });
  });
  it('field ids are unique per table', () => {
    for (const t of TABLES) {
      const ids = SPEC.tables[t].fields.filter(isParam).map((f) => f.id + (f.repeat ? `#${f.repeat}` : ''));
      expect(new Set(ids).size, t).toBe(ids.length);
    }
  });
});

describe.each(TABLES)('field accessors: %s', (t) => {
  const size = SPEC.tables[t].size;
  const fields = SPEC.tables[t].fields.filter(isParam) as ParamField[];

  it('writing a field back does not change the buffer (reserved bits preserved)', () => {
    const buf = Uint8Array.from({ length: size }, (_, i) => (i * 131 + 7) & 0xff);
    const before = buf.slice();
    for (const f of fields) setRaw(buf, f, getRaw(buf, f));
    expect(buf).toEqual(before);
  });

  it('setting a field changes only that field and reads back exactly', () => {
    const base = Uint8Array.from({ length: size }, (_, i) => (i * 29 + 3) & 0xff);
    // sample to keep drumkit (3840 fields) fast but cover every distinct (width, bits) shape
    const step = Math.max(1, Math.floor(fields.length / 600));
    for (let k = 0; k < fields.length; k += step) {
      const f = fields[k]!;
      const w = widthOf(f);
      for (const v of [0, 1, 2 ** w - 1, Math.floor(2 ** w / 2)]) {
        const buf = base.slice();
        setRaw(buf, f, v);
        expect(getRaw(buf, f), `${f.id} v=${v}`).toBe(v);
        const touched = buf.reduce((n, b, i) => n + (b !== base[i] ? 1 : 0), 0);
        expect(touched).toBeLessThanOrEqual(f.nbytes ?? 1);
        for (const g of fields) {
          if (g === f || g.byte < f.byte - 1 || g.byte > f.byte + (f.nbytes ?? 1)) continue;
          const overlap = g.byte === f.byte && g.bits && f.bits && !(g.bits[1] < f.bits[0] || g.bits[0] > f.bits[1]);
          if (!overlap && (g.nbytes ?? 1) === 1 && f.nbytes === undefined) expect(getRaw(buf, g), `${f.id} clobbered ${g.id}`).toBe(getRaw(base, g));
        }
      }
    }
  });
});
