// Generates test/golden/parity.json — the oracle the Swift port (macos/X50Core) must reproduce bit for bit.
//   npx vite-node tools/dev/gen-golden.ts
// Everything here is produced by the TypeScript core; nothing is hand-written. Needs the private full backup for
// the real-data digests (those sections are omitted when it is absent).
import { existsSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import * as sx from '../../src/core/sysex';
import { Library, KIND_TABLE, SLOT_COUNT, slotLabel, patchName, importSyx, exportSyx, type PatchKind } from '../../src/core/model';
import { SPEC, isParam, type ParamField } from '../../src/core/spec';
import { getRaw } from '../../src/core/fields';
import { FX_SLOTS, getEffect, paramMax, paramMin, readEffectParam, EFFECT_COUNT, type FxSlot } from '../../src/core/effects';
import { validatePatch } from '../../src/core/validate';
import { PatchEditor } from '../../src/core/editor';

const hex = (u: Uint8Array) => Buffer.from(u).toString('hex');
const root = join(import.meta.dirname, '..', '..');
const BACKUP = join(root, 'captures', 'private', '2026-11-27-FULL-BACKUP', 'x50-all-data.syx');

// FNV-1a over little-endian int32s — trivial to reproduce in Swift.
class Fnv { h = 2166136261; feed(n: number) { let v = n >>> 0; for (let i = 0; i < 4; i++) { this.h = Math.imul(this.h ^ (v & 0xff), 16777619) >>> 0; v >>>= 8; } } get hex() { return this.h.toString(16).padStart(8, '0'); } }

const out: Record<string, unknown> = {};

// 1. SysEx message vectors -------------------------------------------------------------------------------------
const v: Record<string, string> = {};
const add = (k: string, u: Uint8Array) => { v[k] = hex(u); };
add('modeState', sx.req.modeState(0));
add('currentProgram', sx.req.currentProgram(2));
add('program-bank1-C', sx.req.program(0, 1, 2, 0));
add('program-one-B-17', sx.req.program(5, 2, 1, 17));
add('currentCombination', sx.req.currentCombination(0));
add('combination-one', sx.req.combination(0, 2, 2, 99));
add('currentMulti', sx.req.currentMulti(0));
add('multi-one-77', sx.req.multi(0, true, 77));
add('global', sx.req.global(0));
add('drumkit-one-39', sx.req.drumkit(0, true, 39));
add('arp-one-250', sx.req.arpPattern(0, true, 250));
add('ext-one-63', sx.req.extControl(0, true, 63));
add('all', sx.req.all(0));
add('write-program', sx.write.program(0, 3, 127));
add('write-combination', sx.write.combination(0, 2, 5));
add('write-multi', sx.write.multi(0, 100));
for (const m of [0, 1, 2, 3, 4, 6]) add(`mode-${m}`, sx.modeChange(0, m));
for (const val of [-8192, -1, 0, 1, 127, 128, 8191]) add(`para-${val}`, sx.parameterChange(0, sx.Mode.ProgEdit, 28, 0, val));
add('para-big-id', sx.parameterChange(3, sx.Mode.CombiEdit, 0x1234 & 0x3fff, 0x0155, -77));
add('drumkit-para', sx.drumkitParameterChange(0, 12, 33, 0x81, -5));
add('arp-para', sx.arpParameterChange(0, 200, 15, 7, 3, 99));
add('ext-para', sx.extParameterChange(0, 9, 0x105, 12));
out.sysexVectors = v;
const packCases: Record<string, string> = {};
for (const n of [0, 1, 6, 7, 8, 13, 14, 15, 100]) {
  const d = Uint8Array.from({ length: n }, (_, i) => (i * 73 + 41) & 0xff);
  packCases[String(n)] = `${hex(d)}|${hex(sx.pack7(d))}`;
}
out.packCases = packCases;
out.valueCases = [-8192, -4097, -1, 0, 1, 63, 64, 8191].map((x) => ({ v: x, enc: sx.encodeValue(x) }));
out.replyCases = [[0x23], [0x21], [0x24, 2], [0x22, 0], [0x26, 1], [0x24, 0x40]].map((b) => {
  const m = sx.frame(0, b[0]!, b.slice(1)); return { hex: hex(m), reply: sx.parseReply(m) };
});

// 2. Spec shape --------------------------------------------------------------------------------------------------
const specShape: Record<string, { size: number; params: number }> = {};
for (const t of Object.keys(SPEC.tables) as (keyof typeof SPEC.tables)[]) specShape[t] = { size: SPEC.tables[t].size, params: SPEC.tables[t].fields.filter(isParam).length };
out.specShape = specShape;
const fxShape: Record<string, number> = {};
for (let id = 1; id <= EFFECT_COUNT; id++) { const e = getEffect(id)!; const f = new Fnv(); f.feed(e.params.length); for (const p of e.params) { f.feed(p.ofs); f.feed(p.sub); f.feed(p.width); f.feed(paramMin(p)); f.feed(paramMax(p)); } fxShape[String(id)] = Number('0x' + f.hex); }
out.effectShape = fxShape;

// 3. Real-data digests ---------------------------------------------------------------------------------------------
if (existsSync(BACKUP)) {
  const bytes = new Uint8Array(readFileSync(BACKUP));
  const lib = Library.fromSyx(bytes);
  const kinds: PatchKind[] = ['program', 'combination', 'multi', 'drumkit', 'arpPattern', 'global'];
  const digests: Record<string, { patches: number; values: number; fields: string; effects?: string; violations: number; names: string }> = {};
  for (const kind of kinds) {
    const fields = SPEC.tables[KIND_TABLE[kind]].fields.filter(isParam) as ParamField[];
    const patches = kind === 'global' ? [lib.get('global', 0)!] : lib.list(kind);
    const fh = new Fnv(), eh = new Fnv(), nh = new Fnv();
    let values = 0, viol = 0;
    for (const p of patches) {
      for (const f of fields) { fh.feed(f.byte); fh.feed(getRaw(p.data, f)); values++; }
      viol += validatePatch(p).length;
      if (kind !== 'global') for (const ch of patchName(p)) nh.feed(ch.charCodeAt(0));
      if (kind === 'program' || kind === 'combination' || kind === 'multi') {
        for (const slot of ['ifx', 'mfx1', 'mfx2'] as FxSlot[]) {
          const s = FX_SLOTS[slot]; const id = p.data[s.typeByte]!; eh.feed(id);
          for (const ep of getEffect(id)?.params ?? []) eh.feed(readEffectParam(p.data, s.base, ep));
        }
      }
    }
    digests[kind] = { patches: patches.length, values, fields: fh.hex, effects: kind === 'program' || kind === 'combination' || kind === 'multi' ? eh.hex : undefined, violations: viol, names: nh.hex };
  }
  out.backupDigests = digests;
  out.backupLabels = [0, 127, 128, 130, 383, 511].map((i) => ({ i, program: slotLabel('program', i), combination: i < 384 ? slotLabel('combination', i) : null }));
  const imp = importSyx(bytes);
  out.importCount = imp.patches.length;
  const re = exportSyx(imp.patches.filter((p) => p.kind === 'program').slice(0, 5));
  out.exportFirst5Programs = hex(re).length; // length only; full bytes compared via sha below
  { const f = new Fnv(); for (const b of re) f.feed(b); out.exportFirst5ProgramsDigest = f.hex; }

  // 4. Seeded edit script ---------------------------------------------------------------------------------------
  const seed0 = 0xC0FFEE;
  let s = seed0;
  const rnd = () => { s = (Math.imul(s, 1664525) + 1013904223) >>> 0; return s >>> 8; };
  const prog = lib.get('program', 130)!;
  let clock = 0;
  const ed = new PatchEditor(prog, { now: () => clock });
  let changes = 0, edits = 0;
  ed.subscribe((c) => { changes++; edits += c.edits.length; });
  const params = SPEC.tables.program.fields.filter(isParam) as ParamField[];
  const hashData = () => { const f = new Fnv(); for (const b of ed.data) f.feed(b); return f.hex; };
  const NAMECH = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz 0123456789';
  const cps: string[] = [];
  const N = 600;
  for (let i = 0; i < N; i++) {
    clock += 10;
    const k = rnd() % 100;
    try {
      if (k < 45) {
        const f = params[rnd() % params.length]!;
        const w = (f.nbytes && f.nbytes > 1 ? (f.bitsMsb ? f.bitsMsb[1] - f.bitsMsb[0] + 1 : 8) + 8 * (f.nbytes - 1) : f.bits ? f.bits[1] - f.bits[0] + 1 : 8);
        const signed = (f.ui as { signed?: boolean }).signed === true;
        const mn = signed ? -(2 ** (w - 1)) : 0, mx = signed ? 2 ** (w - 1) - 1 : 2 ** w - 1;
        const range = Math.min(mx - mn + 1, 65536);
        const val = mn + (rnd() % range);
        ed.setField(f, val, { coalesce: rnd() % 2 === 0 });
      } else if (k < 65) {
        const slot = (['ifx', 'mfx1', 'mfx2'] as FxSlot[])[rnd() % 3]!;
        const def = getEffect(ed.data[FX_SLOTS[slot].typeByte]!);
        const co = rnd() % 2 === 0;
        if (def && def.params.length) {
          const p = def.params[rnd() % def.params.length]!;
          const val = paramMin(p) + (rnd() % (paramMax(p) - paramMin(p) + 1));
          ed.setEffectParam(slot, p, val, { coalesce: co });
        } else rnd();
      } else if (k < 72) {
        const slot = (['ifx', 'mfx1', 'mfx2'] as FxSlot[])[rnd() % 3]!;
        ed.setEffectType(slot, rnd() % (EFFECT_COUNT + 1));
      } else if (k < 78) {
        let nm = ''; const len = 1 + (rnd() % 16);
        for (let j = 0; j < len; j++) nm += NAMECH[rnd() % NAMECH.length];
        ed.setName(nm);
      } else if (k < 90) ed.undo();
      else if (k < 96) ed.redo();
      else clock += 1000;
    } catch (e) { if (!(e instanceof RangeError)) throw e; }
    if (i % 20 === 19) cps.push(hashData());
  }
  const finalHash = hashData();
  const depth = { undo: 0, redo: 0 };
  while (ed.undo()) depth.undo++;
  const afterUndoAll = hashData();
  while (ed.redo()) depth.redo++;
  out.editScript = { seed: seed0, ops: N, checkpoints: cps, finalHash, changes, edits, afterUndoAll, afterRedoAll: hashData(), depth, dirty: ed.dirty };
} else {
  console.warn('backup missing — real-data sections omitted');
}

mkdirSync(join(root, 'test', 'golden'), { recursive: true });
writeFileSync(join(root, 'test', 'golden', 'parity.json'), JSON.stringify(out, null, 1) + '\n');
console.log('wrote test/golden/parity.json', Object.keys(out).join(','));
