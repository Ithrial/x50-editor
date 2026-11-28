// Dev helper: print the three effect slots (type + every parameter) of program N from a captured bank dump.
import { readFileSync } from 'node:fs';
import { FX_SLOTS, effectName, getEffect, readEffectParam } from '../../src/core/effects';
import { unpack7 } from '../../src/core/sysex';
const [file, idx = '0'] = process.argv.slice(2);
const raw = new Uint8Array(readFileSync(file!));
const data = unpack7(raw.subarray(8, raw.length - 1));
const prog = data.subarray(Number(idx) * 444, (Number(idx) + 1) * 444);
console.log(`program #${idx}: "${String.fromCharCode(...prog.slice(0, 16))}"`);
for (const [slot, s] of Object.entries(FX_SLOTS)) {
  const id = prog[s.typeByte]!;
  console.log(`  ${s.label}: ${id} = ${effectName(id)}  [${(prog[s.typeByte + 1]! >> 6) & 1 ? 'ON' : 'off'}]`);
  for (const p of getEffect(id)?.params ?? []) console.log(`      ${p.name.padEnd(28)} ${String(readEffectParam(prog, s.base, p)).padStart(6)}   (${p.text})`);
}
