// G1 — real dumps captured from a physical X50 (captures/private is git-ignored; test skips when absent).
import { describe, expect, it } from 'vitest';
import { existsSync, readdirSync, readFileSync } from 'node:fs';
import { join } from 'node:path';
import { buildDump, parseDump } from '../src/core/sysex';
import { SPEC, type TableName } from '../src/core/spec';

const DIR = join(import.meta.dirname, '..', 'captures', 'private', '2026-11-27-x50-readonly');
const have = existsSync(DIR);
const KIND_TABLE: Record<string, TableName> = {
  currentProgram: 'program', program: 'program', currentCombination: 'combination', combination: 'combination',
  currentMulti: 'multi', multi: 'multi', global: 'global', drumkit: 'drumkit', arpPattern: 'arp_pattern', extControl: 'ext_control',
};

describe.skipIf(!have)('real X50 dumps', () => {
  const files = have ? readdirSync(DIR).filter((f) => f.endsWith('.syx') && !f.startsWith('probe')) : [];
  it('found the captured dumps', () => expect(files.length).toBe(10));
  for (const f of files) {
    const raw = new Uint8Array(readFileSync(join(DIR, f)));
    it(`${f}: size matches spec, parse->build is byte-identical`, () => {
      const d = parseDump(raw);
      expect(d.data.length, `${d.kind} unpacked length`).toBe(SPEC.tables[KIND_TABLE[d.kind]!]!.size);
      expect(buildDump(d)).toEqual(raw);
    });
  }
});

// G2 — every effect parameter of every real program must lie inside the range midifx.txt declares for its effect type.
import { FX_SLOTS, getEffect, paramMax, paramMin, readEffectParam } from '../src/core/effects';
import { unpack7 } from '../src/core/sysex';

const BANKS = join(import.meta.dirname, '..', 'captures', 'private', '2026-11-27-banks');
describe.skipIf(!existsSync(BANKS))('real X50 programs: effect parameters', () => {
  const files = existsSync(BANKS) ? readdirSync(BANKS).filter((f) => /^B\d-000\.syx$/.test(f)).sort() : [];
  it('captured banks A-D', () => expect(files).toHaveLength(4));
  it('all effect parameters in range for all 512 programs', () => {
    let checked = 0, types = new Set<number>();
    const bad: string[] = [];
    for (const f of files) {
      const raw = new Uint8Array(readFileSync(join(BANKS, f)));
      expect(raw[4]).toBe(0x4c);
      const data = unpack7(raw.subarray(8, raw.length - 1));
      expect(data.length % 444).toBe(0);
      for (let pi = 0; pi < data.length / 444; pi++) {
        const prog = data.subarray(pi * 444, (pi + 1) * 444);
        for (const [slot, s] of Object.entries(FX_SLOTS)) {
          const id = prog[s.typeByte]!;
          if (id === 0) continue;
          types.add(id);
          const def = getEffect(id);
          if (!def) { bad.push(`${f}#${pi} ${slot}: unknown effect ${id}`); continue; }
          for (const p of def.params) {
            const v = readEffectParam(prog, s.base, p); checked++;
            if (v < paramMin(p) || v > paramMax(p)) bad.push(`${f}#${pi} ${slot} ${def.name}/${p.name}=${v}`);
          }
        }
      }
    }
    expect(bad.slice(0, 10)).toEqual([]);
    expect(checked).toBeGreaterThan(20000);
    expect(types.size).toBeGreaterThan(50);
  });
});

// G2 — the whole factory backup must satisfy the spec descriptors (781,591 values at time of writing).
import { Library } from '../src/core/model';
import { validatePatch } from '../src/core/validate';
const FULL = join(import.meta.dirname, '..', 'captures', 'private', '2026-11-27-FULL-BACKUP', 'x50-all-data.syx');
describe.skipIf(!existsSync(FULL))('real full backup: every field value is legal per the spec', () => {
  it('has no violations in any of 1,075 patches', () => {
    const lib = Library.fromSyx(new Uint8Array(readFileSync(FULL)));
    expect(lib.size).toBe(1 + 40 + 251 + 384 + 512 + 128);
    const bad: string[] = [];
    for (const p of lib.all()) for (const v of validatePatch(p)) bad.push(`${p.kind}#${p.index} ${v.field.id} ${v.field.name}=${v.raw}`);
    expect(bad.slice(0, 10)).toEqual([]);
  });
});
