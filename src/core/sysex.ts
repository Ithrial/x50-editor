/**
 * Korg X50 SysEx transport codec.
 * Source: Korg "X50/microX MIDI Implementation" v1.0 — Function list, *5 (7→8 packing), *19 (value format).
 * No UI, no I/O: pure functions over Uint8Array so it runs in the browser, Node and tests.
 */

export const KORG_ID = 0x42;
export const X50_FAMILY = 0x7a;

/** Function codes (5th byte of the exclusive message). */
export const Fn = {
  // requests (host -> synth)
  ModeStateRequest: 0x12,
  CurrentProgramDumpRequest: 0x10,
  ProgramDumpRequest: 0x1c,
  CurrentCombinationDumpRequest: 0x19,
  CombinationDumpRequest: 0x1d,
  CurrentMultiDumpRequest: 0x16,
  MultiDumpRequest: 0x18,
  GlobalDumpRequest: 0x0e,
  DrumkitDumpRequest: 0x0d,
  ArpPatternDumpRequest: 0x34,
  ExtControlDumpRequest: 0x1e,
  AllDumpRequest: 0x0f,
  ProgramWriteRequest: 0x11,
  CombinationWriteRequest: 0x1a,
  MultiWriteRequest: 0x17,
  // dumps (both directions)
  CurrentProgramDump: 0x40,
  ProgramDump: 0x4c,
  CurrentCombinationDump: 0x49,
  CombinationDump: 0x4d,
  CurrentMultiDump: 0x4a,
  MultiDump: 0x48,
  GlobalDump: 0x51,
  DrumkitDump: 0x52,
  ArpPatternDump: 0x69,
  ExtControlDump: 0x6e,
  AllDump: 0x50,
  ModeChange: 0x4e,
  ParameterChange: 0x41,
  DrumkitParameterChange: 0x53,
  ArpPatternParameterChange: 0x6d,
  ExtControlParameterChange: 0x6f,
  // replies (synth -> host)
  ModeAndState: 0x42,
  FormatError: 0x26,
  LoadCompleted: 0x23,
  LoadError: 0x24,
  WriteError: 0x22,
  WriteCompleted: 0x21,
} as const;
export type FnCode = (typeof Fn)[keyof typeof Fn];

export class SysexError extends Error {}

// ---------------------------------------------------------------------------------------------
// *5  Internal 7 bytes  <->  MIDI 8 bytes.  First MIDI byte carries bit7 of the following 7 bytes
//     (bit0 = first byte). A trailing partial group of n bytes becomes 1 + n MIDI bytes.
// ---------------------------------------------------------------------------------------------

export function packedLength(internalLen: number): number {
  const full = Math.floor(internalLen / 7);
  const rem = internalLen % 7;
  return full * 8 + (rem ? rem + 1 : 0);
}

export function internalLength(midiLen: number): number {
  const full = Math.floor(midiLen / 8);
  const rem = midiLen % 8;
  if (rem === 1) throw new SysexError(`invalid packed length ${midiLen} (dangling MSB byte)`);
  return full * 7 + (rem ? rem - 1 : 0);
}

export function pack7(data: Uint8Array): Uint8Array {
  const out = new Uint8Array(packedLength(data.length));
  let o = 0;
  for (let i = 0; i < data.length; i += 7) {
    const n = Math.min(7, data.length - i);
    let msbs = 0;
    for (let k = 0; k < n; k++) msbs |= ((data[i + k]! >> 7) & 1) << k;
    out[o++] = msbs;
    for (let k = 0; k < n; k++) out[o++] = data[i + k]! & 0x7f;
  }
  return out;
}

export function unpack7(midi: Uint8Array): Uint8Array {
  const out = new Uint8Array(internalLength(midi.length));
  let o = 0;
  for (let i = 0; i < midi.length; i += 8) {
    const n = Math.min(7, midi.length - i - 1);
    const msbs = midi[i]!;
    if ((msbs & 0x80) !== 0) throw new SysexError(`non-7-bit byte at ${i}`);
    for (let k = 0; k < n; k++) {
      const b = midi[i + 1 + k]!;
      if ((b & 0x80) !== 0) throw new SysexError(`non-7-bit byte at ${i + 1 + k}`);
      out[o++] = b | (((msbs >> k) & 1) << 7);
    }
  }
  return out;
}

// ---------------------------------------------------------------------------------------------
// *19  Parameter-change value: 14-bit two's-complement-style (S + 13 bits) split 7/7.
//      MIDI 0SHHHHHL 0LLLLLLL.  Range -8192 .. 8191.
// ---------------------------------------------------------------------------------------------

export function encodeValue(v: number): [number, number] {
  if (!Number.isInteger(v) || v < -8192 || v > 8191) throw new SysexError(`value ${v} out of 14-bit signed range`);
  const u = v & 0x3fff;
  return [(u >> 7) & 0x7f, u & 0x7f];
}

export function decodeValue(msb: number, lsb: number): number {
  const u = ((msb & 0x7f) << 7) | (lsb & 0x7f);
  return u & 0x2000 ? u - 0x4000 : u;
}

// ---------------------------------------------------------------------------------------------
// Framing
// ---------------------------------------------------------------------------------------------

export interface Frame {
  channel: number; // global channel 0-15
  fn: number;
  /** everything between the function byte and F7, still MIDI-packed */
  body: Uint8Array;
}

export function frame(channel: number, fn: number, body: ArrayLike<number> = []): Uint8Array {
  if (channel < 0 || channel > 15) throw new SysexError(`bad channel ${channel}`);
  const out = new Uint8Array(5 + body.length + 1);
  out.set([0xf0, KORG_ID, 0x30 | channel, X50_FAMILY, fn]);
  out.set(body as ArrayLike<number> as Uint8Array, 5);
  out[out.length - 1] = 0xf7;
  // body is 7-bit by construction; guard anyway
  for (let i = 5; i < out.length - 1; i++) if (out[i]! & 0x80) throw new SysexError(`body byte ${i} not 7-bit`);
  return out;
}

export function parseFrame(msg: Uint8Array): Frame {
  if (msg.length < 6 || msg[0] !== 0xf0 || msg[msg.length - 1] !== 0xf7) throw new SysexError('not a complete SysEx message');
  if (msg[1] !== KORG_ID) throw new SysexError('not a Korg message');
  if ((msg[2]! & 0xf0) !== 0x30) throw new SysexError('unexpected format byte');
  if (msg[3] !== X50_FAMILY) throw new SysexError(`unexpected family byte 0x${msg[3]!.toString(16)}`);
  return { channel: msg[2]! & 0x0f, fn: msg[4]!, body: msg.subarray(5, msg.length - 1) };
}

// ---------------------------------------------------------------------------------------------
// Dump messages. `headerLen` = bytes between the function byte and the packed data.
// ---------------------------------------------------------------------------------------------

export type DumpKind =
  | 'currentProgram' | 'program' | 'currentCombination' | 'combination' | 'currentMulti' | 'multi'
  | 'global' | 'drumkit' | 'arpPattern' | 'extControl' | 'all';

interface DumpSpec { kind: DumpKind; fn: number; headerLen: number; table: number | null; }

export const DUMP_SPECS: readonly DumpSpec[] = [
  { kind: 'currentProgram', fn: Fn.CurrentProgramDump, headerLen: 1, table: 1 },
  { kind: 'program', fn: Fn.ProgramDump, headerLen: 3, table: 1 },
  { kind: 'currentCombination', fn: Fn.CurrentCombinationDump, headerLen: 1, table: 2 },
  { kind: 'combination', fn: Fn.CombinationDump, headerLen: 3, table: 2 },
  { kind: 'currentMulti', fn: Fn.CurrentMultiDump, headerLen: 1, table: 3 },
  { kind: 'multi', fn: Fn.MultiDump, headerLen: 3, table: 3 },
  { kind: 'global', fn: Fn.GlobalDump, headerLen: 1, table: 4 },
  { kind: 'drumkit', fn: Fn.DrumkitDump, headerLen: 3, table: 7 },
  { kind: 'arpPattern', fn: Fn.ArpPatternDump, headerLen: 3, table: 8 },
  { kind: 'extControl', fn: Fn.ExtControlDump, headerLen: 3, table: 10 },
  { kind: 'all', fn: Fn.AllDump, headerLen: 2, table: null },
];

const byFn = new Map(DUMP_SPECS.map((s) => [s.fn, s]));

export interface Dump {
  kind: DumpKind;
  channel: number;
  fn: number;
  /** raw header bytes after the function byte (kind/bank/number etc.) — kept verbatim for bit-exact re-emit */
  header: Uint8Array;
  /** unpacked internal data (what TABLE 1-10 byte offsets index into) */
  data: Uint8Array;
}

export function isDumpFn(fn: number): boolean {
  return byFn.has(fn);
}

export function parseDump(msg: Uint8Array): Dump {
  const f = parseFrame(msg);
  const spec = byFn.get(f.fn);
  if (!spec) throw new SysexError(`function 0x${f.fn.toString(16)} is not a dump`);
  if (f.body.length < spec.headerLen) throw new SysexError('dump shorter than its header');
  return {
    kind: spec.kind,
    channel: f.channel,
    fn: f.fn,
    header: f.body.slice(0, spec.headerLen),
    data: unpack7(f.body.subarray(spec.headerLen)),
  };
}

export function buildDump(d: Pick<Dump, 'channel' | 'fn' | 'header' | 'data'>): Uint8Array {
  const spec = byFn.get(d.fn);
  if (!spec) throw new SysexError(`function 0x${d.fn.toString(16)} is not a dump`);
  if (d.header.length !== spec.headerLen) throw new SysexError('wrong header length for function');
  const packed = pack7(d.data);
  const body = new Uint8Array(d.header.length + packed.length);
  body.set(d.header);
  body.set(packed, d.header.length);
  return frame(d.channel, d.fn, body);
}

/** Split a raw byte stream (e.g. a .syx file) into complete F0..F7 messages. */
export function splitSyx(bytes: Uint8Array): Uint8Array[] {
  const out: Uint8Array[] = [];
  let start = -1;
  for (let i = 0; i < bytes.length; i++) {
    if (bytes[i] === 0xf0) start = i;
    else if (bytes[i] === 0xf7 && start >= 0) {
      out.push(bytes.slice(start, i + 1));
      start = -1;
    }
  }
  return out;
}

// ---------------------------------------------------------------------------------------------
// Request / command builders
// ---------------------------------------------------------------------------------------------

/** 'Kind and Bank' byte used by program/combination requests: 00kk 00bb. */
const kb = (kind: number, bank: number) => ((kind & 3) << 4) | (bank & 7);

export const req = {
  modeState: (ch: number) => frame(ch, Fn.ModeStateRequest),
  currentProgram: (ch: number) => frame(ch, Fn.CurrentProgramDumpRequest, [0]),
  /** kind 0 = all programs, 1 = one bank, 2 = one program */
  program: (ch: number, kind: 0 | 1 | 2, bank: number, program: number) =>
    frame(ch, Fn.ProgramDumpRequest, [kb(kind, bank), program & 0x7f, 0]),
  currentCombination: (ch: number) => frame(ch, Fn.CurrentCombinationDumpRequest, [0]),
  combination: (ch: number, kind: 0 | 1 | 2, bank: number, no: number) =>
    frame(ch, Fn.CombinationDumpRequest, [kb(kind, bank), no & 0x7f, 0]),
  currentMulti: (ch: number) => frame(ch, Fn.CurrentMultiDumpRequest, [0]),
  multi: (ch: number, one: boolean, no: number) => frame(ch, Fn.MultiDumpRequest, [one ? 1 : 0, no & 0x7f, 0]),
  global: (ch: number) => frame(ch, Fn.GlobalDumpRequest, [0]),
  drumkit: (ch: number, one: boolean, no: number) => frame(ch, Fn.DrumkitDumpRequest, [one ? 1 : 0, no & 0x3f, 0]),
  arpPattern: (ch: number, one: boolean, no: number) =>
    frame(ch, Fn.ArpPatternDumpRequest, [one ? 0x40 : 0, (no >> 7) & 1, no & 0x7f]),
  extControl: (ch: number, one: boolean, no: number) => frame(ch, Fn.ExtControlDumpRequest, [one ? 1 : 0, 0, no & 0x3f]),
  all: (ch: number) => frame(ch, Fn.AllDumpRequest, [0]),
};

export const write = {
  program: (ch: number, bank: number, no: number) => frame(ch, Fn.ProgramWriteRequest, [bank & 7, no & 0x7f]),
  combination: (ch: number, bank: number, no: number) => frame(ch, Fn.CombinationWriteRequest, [bank & 3, no & 0x7f]),
  multi: (ch: number, no: number) => frame(ch, Fn.MultiWriteRequest, [0, no & 0x7f]),
};

/** *18 */
export enum Mode { CombiPlay = 0, CombiEdit = 1, ProgPlay = 2, ProgEdit = 3, Multi = 4, Global = 6 }

export const modeChange = (ch: number, mode: Mode) => frame(ch, Fn.ModeChange, [mode]);

/** (28) PARAMETER CHANGE — mode + 2-byte ID + 2-byte SUB ID + value. */
export function parameterChange(ch: number, mode: Mode, id: number, sub: number, value: number): Uint8Array {
  const [vm, vl] = encodeValue(value);
  return frame(ch, Fn.ParameterChange, [mode, (id >> 7) & 0x7f, id & 0x7f, (sub >> 7) & 0x7f, sub & 0x7f, vm, vl]);
}

/** (29) DRUMKIT PARAMETER CHANGE */
export function drumkitParameterChange(ch: number, kit: number, index: number, param: number, value: number): Uint8Array {
  const [vm, vl] = encodeValue(value);
  return frame(ch, Fn.DrumkitParameterChange, [kit & 0x3f, index & 0x7f, (param >> 7) & 0x7f, param & 0x7f, vm, vl]);
}

/** (30) ARPEGGIO PATTERN PARAMETER CHANGE — spec puts the parameter number in the *MSB* byte. */
export function arpParameterChange(ch: number, pattern: number, step: number, tone: number, param: number, value: number): Uint8Array {
  const [vm, vl] = encodeValue(value);
  return frame(ch, Fn.ArpPatternParameterChange, [0, (pattern >> 7) & 1, pattern & 0x7f, step & 0x7f, tone & 0x7f, param & 0x7f, 0, vm, vl]);
}

/** (31) EXT.CONTROL PARAMETER CHANGE */
export function extParameterChange(ch: number, setup: number, param: number, value: number): Uint8Array {
  const [vm, vl] = encodeValue(value);
  return frame(ch, Fn.ExtControlParameterChange, [setup & 0x3f, (param >> 7) & 0x7f, param & 0x7f, vm, vl]);
}

// ---------------------------------------------------------------------------------------------
// Replies
// ---------------------------------------------------------------------------------------------

export type Reply =
  | { type: 'ack' }
  | { type: 'writeOk' }
  | { type: 'loadError'; code: number; reason: string }
  | { type: 'writeError'; code: number; reason: string }
  | { type: 'formatError'; code: number; reason: string };

const LOAD_ERR: Record<number, string> = { 0: 'destination memory is protected', 1: 'destination bank/program/parameter does not exist', 2: 'wrong mode', 3: 'memory overflow', 0x40: 'other error' };
const WRITE_ERR: Record<number, string> = { 0: 'destination memory is protected', 1: 'destination bank/program does not exist', 2: 'wrong mode', 0x40: 'other error' };
const FMT_ERR: Record<number, string> = { 0: 'received data length is wrong', 1: 'function code not registered', 0x40: 'other error' };

export function parseReply(msg: Uint8Array): Reply | null {
  const f = parseFrame(msg);
  const code = f.body[0] ?? 0;
  switch (f.fn) {
    case Fn.LoadCompleted: return { type: 'ack' };
    case Fn.WriteCompleted: return { type: 'writeOk' };
    case Fn.LoadError: return { type: 'loadError', code, reason: LOAD_ERR[code] ?? `code ${code}` };
    case Fn.WriteError: return { type: 'writeError', code, reason: WRITE_ERR[code] ?? `code ${code}` };
    case Fn.FormatError: return { type: 'formatError', code, reason: FMT_ERR[code] ?? `code ${code}` };
    default: return null;
  }
}
