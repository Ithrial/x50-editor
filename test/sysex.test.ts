import { describe, expect, it } from 'vitest';
import {
  Fn, Mode, buildDump, decodeValue, encodeValue, frame, internalLength, pack7, packedLength, parseDump, parseFrame,
  parseReply, parameterChange, req, splitSyx, unpack7,
} from '../src/core/sysex';

const hex = (u: Uint8Array) => [...u].map((b) => b.toString(16).padStart(2, '0')).join(' ');

describe('7->8 packing (*5)', () => {
  it('matches the bit image in the spec', () => {
    // 7 bytes A..G, only A and G have bit7 set  ->  MSB byte 0GFEDCBA = 0b1000001
    const a = Uint8Array.of(0x81, 0x02, 0x03, 0x04, 0x05, 0x06, 0xf7);
    const p = pack7(a);
    expect(hex(p)).toBe('41 01 02 03 04 05 06 77');
    expect(unpack7(p)).toEqual(a);
  });

  it('round-trips every length 0..60 with random data', () => {
    let seed = 12345;
    const rnd = () => (seed = (seed * 1103515245 + 12345) & 0x7fffffff) >> 8 & 0xff;
    for (let n = 0; n <= 60; n++) {
      const d = Uint8Array.from({ length: n }, rnd);
      const p = pack7(d);
      expect(p.length).toBe(packedLength(n));
      expect(internalLength(p.length)).toBe(n);
      expect(p.every((b) => b < 0x80)).toBe(true);
      expect(unpack7(p)).toEqual(d);
    }
  });

  it('partial trailing group uses 1 + n bytes', () => {
    expect(packedLength(444)).toBe(63 * 8 + 4); // program: 444 = 63*7 + 3
    expect(packedLength(4112)).toBe(587 * 8 + 4);
  });

  it('rejects malformed packed streams', () => {
    expect(() => unpack7(Uint8Array.of(0x00))).toThrow();
    expect(() => unpack7(Uint8Array.of(0x00, 0x80))).toThrow();
  });
});

describe('parameter value format (*19)', () => {
  it('encodes known values', () => {
    expect(encodeValue(0)).toEqual([0, 0]);
    expect(encodeValue(127)).toEqual([0, 127]);
    expect(encodeValue(128)).toEqual([1, 0]);
    expect(encodeValue(-1)).toEqual([0x7f, 0x7f]);
    expect(encodeValue(-8192)).toEqual([0x40, 0]);
    expect(encodeValue(8191)).toEqual([0x3f, 0x7f]);
  });
  it('round-trips the whole 14-bit signed range', () => {
    for (let v = -8192; v <= 8191; v++) {
      const [m, l] = encodeValue(v);
      expect(m < 0x80 && l < 0x80).toBe(true);
      expect(decodeValue(m, l)).toBe(v);
    }
  });
  it('rejects out-of-range', () => {
    expect(() => encodeValue(8192)).toThrow();
    expect(() => encodeValue(-8193)).toThrow();
    expect(() => encodeValue(1.5)).toThrow();
  });
});

describe('framing and builders', () => {
  it('builds the documented request messages', () => {
    expect(hex(req.modeState(0))).toBe('f0 42 30 7a 12 f7');
    expect(hex(req.currentProgram(3))).toBe('f0 42 33 7a 10 00 f7');
    expect(hex(req.program(0, 2, 1, 5))).toBe('f0 42 30 7a 1c 21 05 00 f7'); // kind=2 bank=1 prog=5
    expect(hex(req.arpPattern(0, true, 200))).toBe('f0 42 30 7a 34 40 01 48 f7');
    expect(hex(req.all(0))).toBe('f0 42 30 7a 0f 00 f7');
  });
  it('builds PARAMETER CHANGE', () => {
    expect(hex(parameterChange(0, Mode.ProgEdit, 30, 2, 64))).toBe('f0 42 30 7a 41 03 00 1e 00 02 00 40 f7');
    expect(hex(parameterChange(0, Mode.ProgEdit, 0, 24, -12))).toBe('f0 42 30 7a 41 03 00 00 00 18 7f 74 f7');
  });
  it('parses frames and rejects foreign messages', () => {
    const f = parseFrame(frame(5, Fn.GlobalDumpRequest, [0]));
    expect(f).toMatchObject({ channel: 5, fn: 0x0e });
    expect(() => parseFrame(Uint8Array.of(0xf0, 0x41, 0x30, 0x7a, 0x12, 0xf7))).toThrow();
    expect(() => parseFrame(Uint8Array.of(0xf0, 0x42, 0x30, 0x7a, 0x12))).toThrow();
  });
  it('parses replies', () => {
    expect(parseReply(frame(0, Fn.LoadCompleted))).toEqual({ type: 'ack' });
    expect(parseReply(frame(0, Fn.LoadError, [0]))).toMatchObject({ type: 'loadError', reason: expect.stringContaining('protected') });
    expect(parseReply(frame(0, Fn.WriteCompleted))).toEqual({ type: 'writeOk' });
  });
});

describe('dump messages', () => {
  it('parse -> build is byte-identical (program dump)', () => {
    const data = Uint8Array.from({ length: 444 }, (_, i) => (i * 37 + 11) & 0xff);
    const header = Uint8Array.of(0x00, 0x00, 0x05); // X50, kind/bank, program
    const msg = buildDump({ channel: 0, fn: Fn.ProgramDump, header, data });
    const d = parseDump(msg);
    expect(d.kind).toBe('program');
    expect(d.data).toEqual(data);
    expect(buildDump(d)).toEqual(msg);
  });
  it('splits a multi-message .syx stream', () => {
    const a = frame(0, Fn.GlobalDumpRequest, [0]);
    const b = frame(0, Fn.AllDumpRequest, [0]);
    const s = new Uint8Array(a.length + b.length + 2);
    s.set(a, 0); s[a.length] = 0x00; s.set(b, a.length + 1);
    expect(splitSyx(s)).toEqual([a, b]);
  });
});
