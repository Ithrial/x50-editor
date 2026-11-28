import { SPEC, type TableName } from './spec';
import { Fn, SysexError, buildDump, parseDump, splitSyx, type Dump } from './sysex';

/** Every kind of storable thing on the X50. `global` has no slot index (there is exactly one). */
export type PatchKind = 'program' | 'combination' | 'multi' | 'drumkit' | 'arpPattern' | 'extControl' | 'global';

export const KIND_TABLE: Record<PatchKind, TableName> = {
  program: 'program', combination: 'combination', multi: 'multi', drumkit: 'drumkit',
  arpPattern: 'arp_pattern', extControl: 'ext_control', global: 'global',
};
export const KIND_LABEL: Record<PatchKind, string> = {
  program: 'Program', combination: 'Combination', multi: 'Multi', drumkit: 'Drum kit',
  arpPattern: 'Arpeggio pattern', extControl: 'Ext. control setup', global: 'Global',
};

/** Number of slots of each kind on the X50 (programs A-D, combinations A-C; E is microX only). */
export const SLOT_COUNT: Record<PatchKind, number> = {
  program: 512, combination: 384, multi: 128, drumkit: 40, arpPattern: 251, extControl: 64, global: 1,
};
/** Slots per bank for the bank-organised kinds. */
export const BANK_SIZE = 128;

/**
 * One storable object. `index` is the flat slot number inside its kind (program 130 = bank B 002) or
 * `null` for the synth's *edit buffer* ("current" dumps), which has no slot.
 */
export interface Patch {
  kind: PatchKind;
  index: number | null;
  data: Uint8Array;
}

export const tableSize = (kind: PatchKind): number => SPEC.tables[KIND_TABLE[kind]].size;

export function newPatch(kind: PatchKind, index: number | null = null, data?: Uint8Array): Patch {
  const size = tableSize(kind);
  if (data && data.length !== size) throw new SysexError(`${kind} needs ${size} bytes, got ${data.length}`);
  return { kind, index, data: data ? data.slice() : new Uint8Array(size) };
}
export const clonePatch = (p: Patch): Patch => ({ ...p, data: p.data.slice() });
export const patchesEqual = (a: Patch, b: Patch): boolean =>
  a.kind === b.kind && a.index === b.index && a.data.length === b.data.length && a.data.every((v, i) => v === b.data[i]);

// --- naming -----------------------------------------------------------------------------------

export const NAME_LEN = 16;
export const hasName = (kind: PatchKind): boolean => kind !== 'global';

export function patchName(p: Patch): string {
  if (!hasName(p.kind)) return KIND_LABEL[p.kind];
  let s = '';
  for (let i = 0; i < NAME_LEN; i++) { const c = p.data[i]!; s += c >= 0x20 && c < 0x7f ? String.fromCharCode(c) : '?'; }
  return s.trimEnd();
}
/** Names are printable ASCII, space padded to 16 characters. */
export function encodeName(name: string): Uint8Array {
  const out = new Uint8Array(NAME_LEN).fill(0x20);
  for (let i = 0; i < Math.min(NAME_LEN, name.length); i++) {
    const c = name.charCodeAt(i);
    if (c < 0x20 || c > 0x7e) throw new RangeError(`name character ${JSON.stringify(name[i])} is not printable ASCII`);
    out[i] = c;
  }
  return out;
}

/** "A000"-style bank/number label for programs and combinations; plain number for the rest. */
export function slotLabel(kind: PatchKind, index: number | null): string {
  if (index === null) return 'edit buffer';
  if (kind === 'program' || kind === 'combination') {
    return `${'ABCDE'[Math.floor(index / BANK_SIZE)]}${String(index % BANK_SIZE).padStart(3, '0')}`;
  }
  return String(index).padStart(3, '0');
}

// --- dump <-> patches -------------------------------------------------------------------------

const BANKED: Partial<Record<PatchKind, number>> = { program: 4, combination: 3 };

/** Split one parsed dump into patches. Bank/all dumps become one patch per slot. */
export function patchesFromDump(d: Dump): Patch[] {
  const one = (kind: PatchKind, index: number | null): Patch[] => {
    const sz = tableSize(kind);
    if (d.data.length !== sz) throw new SysexError(`${d.kind} dump is ${d.data.length} bytes, expected ${sz}`);
    return [{ kind, index, data: d.data.slice() }];
  };
  const many = (kind: PatchKind, start: number, expect: number | null): Patch[] => {
    const sz = tableSize(kind);
    if (d.data.length % sz !== 0 || d.data.length === 0) throw new SysexError(`${d.kind} dump length ${d.data.length} is not a multiple of ${sz}`);
    const n = d.data.length / sz;
    if (expect !== null && n !== expect) throw new SysexError(`${d.kind} dump holds ${n} slots, expected ${expect}`);
    if (start + n > SLOT_COUNT[kind]) throw new SysexError(`${d.kind} dump runs past the last ${kind} slot`);
    return Array.from({ length: n }, (_, i) => ({ kind, index: start + i, data: d.data.slice(i * sz, (i + 1) * sz) }));
  };
  const h = d.header;
  switch (d.kind) {
    case 'currentProgram': return one('program', null);
    case 'currentCombination': return one('combination', null);
    case 'currentMulti': return one('multi', null);
    case 'global': return one('global', 0);
    case 'program':
    case 'combination': {
      const kind: PatchKind = d.kind;
      const k = (h[1]! >> 4) & 3, bank = h[1]! & 7, no = h[2]!;
      if (bank >= BANKED[kind]!) throw new SysexError(`${kind} bank ${bank} does not exist on the X50`);
      if (k === 0) return many(kind, 0, SLOT_COUNT[kind]);
      if (k === 1) return many(kind, bank * BANK_SIZE, BANK_SIZE);
      if (k === 2) return many(kind, bank * BANK_SIZE + no, 1);
      throw new SysexError(`${kind} dump has unknown kind ${k}`);
    }
    case 'multi': return h[0] === 0 ? many('multi', 0, SLOT_COUNT.multi) : many('multi', h[1]!, 1);
    case 'drumkit': return h[0] === 0 ? many('drumkit', 0, SLOT_COUNT.drumkit) : many('drumkit', h[1]!, 1);
    case 'arpPattern': return (h[0]! & 0x40) === 0 ? many('arpPattern', 0, SLOT_COUNT.arpPattern) : many('arpPattern', (h[1]! << 7) | h[2]!, 1);
    case 'extControl': return h[0] === 0 ? many('extControl', 0, SLOT_COUNT.extControl) : many('extControl', h[2]!, 1);
    case 'all': return splitAll(d.data);
  }
}

/** X50 All-Data layout (verified on hardware): global, drumkits, arp patterns, combinations, programs, multis.
 *  Ext.Control setups are *not* included on the X50 (microX only). */
export const ALL_LAYOUT: readonly PatchKind[] = ['global', 'drumkit', 'arpPattern', 'combination', 'program', 'multi'];
export const ALL_SIZE = ALL_LAYOUT.reduce((n, k) => n + SLOT_COUNT[k] * tableSize(k), 0);

function splitAll(data: Uint8Array): Patch[] {
  if (data.length !== ALL_SIZE) throw new SysexError(`All-Data dump is ${data.length} bytes, X50 layout needs ${ALL_SIZE}`);
  const out: Patch[] = [];
  let pos = 0;
  for (const kind of ALL_LAYOUT) {
    const sz = tableSize(kind);
    for (let i = 0; i < SLOT_COUNT[kind]; i++, pos += sz) out.push({ kind, index: i, data: data.slice(pos, pos + sz) });
  }
  return out;
}

/** Encode one patch as a single-object dump message (the format the synth sends for "1 program" etc.).
 *  NOTE: if *sent to the synth* this loads/overwrites data — export and file saving only use it as a byte format. */
export function dumpFromPatch(p: Patch, channel = 0): Uint8Array {
  const i = p.index;
  const bank = i === null ? 0 : Math.floor(i / BANK_SIZE), no = i === null ? 0 : i % BANK_SIZE;
  const mk = (fn: number, header: number[]) => buildDump({ channel, fn, header: Uint8Array.from(header), data: p.data });
  switch (p.kind) {
    case 'program': return i === null ? mk(Fn.CurrentProgramDump, [0]) : mk(Fn.ProgramDump, [0, (2 << 4) | bank, no]);
    case 'combination': return i === null ? mk(Fn.CurrentCombinationDump, [0]) : mk(Fn.CombinationDump, [0, (2 << 4) | bank, no]);
    case 'multi': return i === null ? mk(Fn.CurrentMultiDump, [0]) : mk(Fn.MultiDump, [1, i, 0]);
    case 'drumkit': return mk(Fn.DrumkitDump, [1, need(i), 0]);
    case 'arpPattern': { const n = need(i); return mk(Fn.ArpPatternDump, [0x40, n >> 7, n & 0x7f]); }
    case 'extControl': return mk(Fn.ExtControlDump, [1, 0, need(i)]);
    case 'global': return mk(Fn.GlobalDump, [0]);
  }
}
function need(i: number | null): number {
  if (i === null) throw new SysexError('this kind has no edit buffer; it needs a slot number');
  return i;
}

// --- .syx files -------------------------------------------------------------------------------

export interface ImportResult {
  patches: Patch[];
  /** messages that were valid SysEx but not X50 dumps (requests, acks, other manufacturers) */
  skipped: { index: number; reason: string }[];
}

/** Read a .syx file / byte stream into patches. Later copies of a slot replace earlier ones. */
export function importSyx(bytes: Uint8Array): ImportResult {
  const msgs = splitSyx(bytes);
  if (msgs.length === 0) throw new SysexError('no SysEx messages found in file');
  const bySlot = new Map<string, Patch>();
  const skipped: ImportResult['skipped'] = [];
  msgs.forEach((m, index) => {
    let d: Dump;
    try { d = parseDump(m); } catch (e) { skipped.push({ index, reason: (e as Error).message }); return; }
    for (const p of patchesFromDump(d)) bySlot.set(`${p.kind}:${p.index}`, p);
  });
  return { patches: [...bySlot.values()], skipped };
}

/** Serialise patches as concatenated single-object dumps — a standard .syx file. */
export function exportSyx(patches: readonly Patch[], channel = 0): Uint8Array {
  const parts = patches.map((p) => dumpFromPatch(p, channel));
  const out = new Uint8Array(parts.reduce((n, a) => n + a.length, 0));
  let pos = 0;
  for (const a of parts) { out.set(a, pos); pos += a.length; }
  return out;
}

// --- library ----------------------------------------------------------------------------------

/** A set of patches addressed by (kind, slot): a backup, a file, or the contents of the synth. */
export class Library {
  private readonly slots = new Map<string, Patch>();
  private static key = (kind: PatchKind, index: number | null) => `${kind}:${index}`;

  constructor(patches: Iterable<Patch> = []) { for (const p of patches) this.put(p); }

  put(p: Patch): void { this.slots.set(Library.key(p.kind, p.index), clonePatch(p)); }
  get(kind: PatchKind, index: number | null): Patch | undefined { return this.slots.get(Library.key(kind, index)); }
  has(kind: PatchKind, index: number | null): boolean { return this.slots.has(Library.key(kind, index)); }
  list(kind: PatchKind): Patch[] {
    return [...this.slots.values()].filter((p) => p.kind === kind && p.index !== null).sort((a, b) => a.index! - b.index!);
  }
  get size(): number { return this.slots.size; }
  all(): Patch[] { return [...this.slots.values()]; }

  /** Slots whose bytes differ from `baseline` (or exist only on one side). */
  diff(baseline: Library): { kind: PatchKind; index: number | null }[] {
    const keys = new Set([...this.slots.keys(), ...baseline.slots.keys()]);
    const out: { kind: PatchKind; index: number | null }[] = [];
    for (const k of keys) {
      const a = this.slots.get(k), b = baseline.slots.get(k);
      if (!a || !b || !patchesEqual(a, b)) { const p = (a ?? b)!; out.push({ kind: p.kind, index: p.index }); }
    }
    return out;
  }

  static fromSyx(bytes: Uint8Array): Library { return new Library(importSyx(bytes).patches); }
}
