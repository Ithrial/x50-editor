import type { ParamField } from './spec';

/** Mask for the bits a single-byte field occupies (whole byte when no bit range). */
export function maskOf(f: ParamField): number {
  if (f.nbytes && f.nbytes > 1) return 0xff;
  if (!f.bits) return 0xff;
  return ((1 << (f.bits[1] - f.bits[0] + 1)) - 1) << f.bits[0];
}

/** Total value width in bits (multi-byte fields: MSB-part bits + 8 per following byte). */
export function widthOf(f: ParamField): number {
  if (f.nbytes && f.nbytes > 1) {
    const msb = f.bitsMsb ? f.bitsMsb[1] - f.bitsMsb[0] + 1 : 8;
    return msb + 8 * (f.nbytes - 1);
  }
  return f.bits ? f.bits[1] - f.bits[0] + 1 : 8;
}

/** Raw unsigned value of a field inside an unpacked dump buffer. */
export function getRaw(buf: Uint8Array, f: ParamField): number {
  if (f.nbytes && f.nbytes > 1) {
    const lo = f.bitsMsb ? f.bitsMsb[0] : 0;
    const w = f.bitsMsb ? f.bitsMsb[1] - f.bitsMsb[0] + 1 : 8;
    let v = (buf[f.byte]! >> lo) & ((1 << w) - 1);
    for (let i = 1; i < f.nbytes; i++) v = v * 256 + buf[f.byte + i]!;
    return v;
  }
  return (buf[f.byte]! & maskOf(f)) >> (f.bits ? f.bits[0] : 0);
}

/** Write a raw unsigned value, touching only this field's bits (reserved/neighbour bits preserved). */
export function setRaw(buf: Uint8Array, f: ParamField, value: number): void {
  const w = widthOf(f);
  const v = value & (w > 30 ? 0xffffffff : (1 << w) - 1);
  if (f.nbytes && f.nbytes > 1) {
    for (let i = f.nbytes - 1; i >= 1; i--) buf[f.byte + i] = (value / 2 ** (8 * (f.nbytes - 1 - i))) & 0xff;
    const lo = f.bitsMsb ? f.bitsMsb[0] : 0;
    const msbW = f.bitsMsb ? f.bitsMsb[1] - f.bitsMsb[0] + 1 : 8;
    const m = ((1 << msbW) - 1) << lo;
    const part = Math.floor(v / 2 ** (8 * (f.nbytes - 1))) & ((1 << msbW) - 1);
    buf[f.byte] = (buf[f.byte]! & ~m) | (part << lo);
    return;
  }
  const m = maskOf(f);
  const sh = f.bits ? f.bits[0] : 0;
  buf[f.byte] = (buf[f.byte]! & ~m) | ((v << sh) & m);
}

/** Two's-complement interpretation for signed fields. */
export const toSigned = (raw: number, width: number) => (raw >= 2 ** (width - 1) ? raw - 2 ** width : raw);
export const fromSigned = (v: number, width: number) => (v < 0 ? v + 2 ** width : v);
