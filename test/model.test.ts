import { describe, expect, it } from 'vitest';
import { existsSync, readdirSync, readFileSync } from 'node:fs';
import { join } from 'node:path';
import { ALL_SIZE, Library, SLOT_COUNT, dumpFromPatch, encodeName, exportSyx, importSyx, newPatch, patchName, patchesFromDump, slotLabel, tableSize, type PatchKind } from '../src/core/model';
import { parseDump, Fn, frame, buildDump } from '../src/core/sysex';

const caps = join(import.meta.dirname, '..', 'captures', 'private');
const ONE = join(caps, '2026-11-27-x50-readonly'), BANKS = join(caps, '2026-11-27-banks'), ALL = join(caps, '2026-11-27-FULL-BACKUP', 'x50-all-data.syx');
const read = (p: string) => new Uint8Array(readFileSync(p));

describe('names and labels', () => {
  it('encodes names space-padded and rejects non-ASCII', () => {
    expect([...encodeName('Hi')].slice(0, 4)).toEqual([0x48, 0x69, 0x20, 0x20]);
    expect(encodeName('x'.repeat(40))).toHaveLength(16);
    expect(() => encodeName('Café')).toThrow(RangeError);
  });
  it('labels slots', () => {
    expect(slotLabel('program', 130)).toBe('B002');
    expect(slotLabel('combination', 383)).toBe('C127');
    expect(slotLabel('multi', 5)).toBe('005');
    expect(slotLabel('program', null)).toBe('edit buffer');
  });
  it('patchName trims and masks non-printables', () => {
    const p = newPatch('program'); p.data.set(encodeName('Hello')); p.data[10] = 0x01;
    expect(patchName(p)).toBe('Hello     ?');   // interior spaces kept, bad byte masked
  });
});

describe('dump <-> patch (synthetic)', () => {
  it('every single-object encoding survives parse -> patches -> encode', () => {
    const kinds: [PatchKind, number | null][] = [['program', 0], ['program', 511], ['program', null], ['combination', 383], ['combination', null],
      ['multi', 127], ['multi', null], ['drumkit', 39], ['arpPattern', 250], ['arpPattern', 129], ['extControl', 63], ['global', 0]];
    for (const [kind, index] of kinds) {
      const p = newPatch(kind, index); p.data.forEach((_, i) => (p.data[i] = (i * 31 + 7) & 0xff));
      const msg = dumpFromPatch(p, 3);
      const back = patchesFromDump(parseDump(msg));
      expect(back, `${kind}#${index}`).toHaveLength(1);
      expect(back[0]).toMatchObject({ kind, index: kind === 'global' ? 0 : index });
      expect(back[0]!.data).toEqual(p.data);
    }
  });
  it('rejects bad sizes, missing banks and unknown kinds', () => {
    const bad = buildDump({ channel: 0, fn: Fn.ProgramDump, header: Uint8Array.of(0, 0x20, 0), data: new Uint8Array(443) });
    expect(() => patchesFromDump(parseDump(bad))).toThrow(/not a multiple of 444/);
    const noBank = buildDump({ channel: 0, fn: Fn.ProgramDump, header: Uint8Array.of(0, 0x24, 0), data: new Uint8Array(444) });
    expect(() => patchesFromDump(parseDump(noBank))).toThrow(/bank 4/);
    const ofs = buildDump({ channel: 0, fn: Fn.CombinationDump, header: Uint8Array.of(0, 0x23, 0), data: new Uint8Array(544) });
    expect(() => patchesFromDump(parseDump(ofs))).toThrow(/bank 3/);
  });
  it('file import skips non-dump messages and lets later copies win', () => {
    const a = newPatch('program', 4); a.data[20] = 1; const b = newPatch('program', 4); b.data[20] = 2;
    const junk = frame(0, Fn.ModeStateRequest);
    const file = new Uint8Array([...dumpFromPatch(a), ...junk, ...dumpFromPatch(b)]);
    const r = importSyx(file);
    expect(r.patches).toHaveLength(1); expect(r.patches[0]!.data[20]).toBe(2);
    expect(r.skipped).toHaveLength(1);
    expect(() => importSyx(new Uint8Array([1, 2, 3]))).toThrow(/no SysEx/);
  });
  it('export -> import is lossless and Library.diff sees edits', () => {
    const ps = [newPatch('program', 0), newPatch('program', 130), newPatch('combination', 5), newPatch('global', 0)];
    ps.forEach((p, n) => p.data.fill(n + 1));
    const lib = Library.fromSyx(exportSyx(ps));
    expect(lib.size).toBe(4);
    const base = new Library(ps);
    expect(lib.diff(base)).toEqual([]);
    const edited = new Library(ps); edited.get('program', 130)!.data[7] = 99;
    expect(edited.diff(base)).toEqual([{ kind: 'program', index: 130 }]);
  });
});

describe.skipIf(!existsSync(ONE))('real single-object dumps', () => {
  const files = existsSync(ONE) ? readdirSync(ONE).filter((f) => f.endsWith('.syx') && !f.startsWith('probe')) : [];
  for (const f of files) {
    it(`${f}: patch -> dump re-encodes byte-identically`, () => {
      const raw = read(join(ONE, f));
      const ps = patchesFromDump(parseDump(raw));
      expect(ps).toHaveLength(1);
      expect(dumpFromPatch(ps[0]!)).toEqual(raw);
    });
  }
});

describe.skipIf(!existsSync(BANKS))('real bank dumps', () => {
  it('A-D split into 128 programs each at the right slots', () => {
    const all = [0, 1, 2, 3].flatMap((b) => patchesFromDump(parseDump(read(join(BANKS, `B${b}-000.syx`)))));
    expect(all).toHaveLength(512);
    expect(all.map((p) => p.index)).toEqual(Array.from({ length: 512 }, (_, i) => i));
    expect(patchName(all[0]!)).toBe('Stereo piano');
  });
});

describe.skipIf(!existsSync(ALL))('real All-Data dump (full backup)', () => {
  const raw = existsSync(ALL) ? read(ALL) : new Uint8Array();
  const lib = existsSync(ALL) ? Library.fromSyx(raw) : new Library();
  it('has the X50 layout: size and slot counts', () => {
    expect(parseDump(raw).data.length).toBe(ALL_SIZE);
    for (const k of ['program', 'combination', 'multi', 'drumkit', 'arpPattern'] as PatchKind[]) expect(lib.list(k), k).toHaveLength(SLOT_COUNT[k]);
    expect(lib.has('global', 0)).toBe(true);
    expect(lib.has('extControl', 0)).toBe(false); // microX only
    expect(lib.get('global', 0)!.data).toHaveLength(tableSize('global'));
  });
  it('embedded programs equal the separately captured banks A-D (verifies section order)', () => {
    if (!existsSync(BANKS)) return;
    const banks = [0, 1, 2, 3].flatMap((b) => patchesFromDump(parseDump(read(join(BANKS, `B${b}-000.syx`)))));
    const progs = lib.list('program');
    expect(banks.every((p, i) => progs[i]!.data.every((v, j) => v === p.data[j]))).toBe(true);
  });
  it('embedded patches equal the single-object captures (combination A000, multi 000, drumkit 00, arp 000, global)', () => {
    if (!existsSync(ONE)) return;
    const cmp = (f: string, kind: PatchKind, idx: number) => expect(lib.get(kind, idx)!.data, f).toEqual(patchesFromDump(parseDump(read(join(ONE, f))))[0]!.data);
    cmp('combi_A000-000.syx', 'combination', 0); cmp('multi_000-000.syx', 'multi', 0);
    cmp('drumkit_00-000.syx', 'drumkit', 0); cmp('arp_000-000.syx', 'arpPattern', 0); cmp('global-000.syx', 'global', 0);
  });
  it('names decode for every slot of every named kind', () => {
    for (const k of ['program', 'combination', 'multi', 'drumkit', 'arpPattern'] as PatchKind[])
      for (const p of lib.list(k)) expect([...p.data.slice(0, 16)].every((c) => c >= 0x20 && c < 0x7f), `${k}#${p.index}`).toBe(true);
  });
  it('export -> import of the whole backup is lossless', () => {
    const again = Library.fromSyx(exportSyx(lib.all()));
    expect(again.size).toBe(lib.size);
    expect(again.diff(lib)).toEqual([]);
  });
});
