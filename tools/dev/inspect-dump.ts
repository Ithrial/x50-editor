// Dev helper: decode a .syx dump through the generated spec and print names + a sample of parameters.
import { readFileSync } from 'node:fs';
import { parseDump } from '../../src/core/sysex';
import { SPEC, isParam, type TableName, type ParamField } from '../../src/core/spec';
import { getRaw, toSigned } from '../../src/core/fields';

const KIND_TABLE: Record<string, TableName> = { currentProgram: 'program', program: 'program', currentCombination: 'combination', combination: 'combination', currentMulti: 'multi', multi: 'multi', global: 'global', drumkit: 'drumkit', arpPattern: 'arp_pattern', extControl: 'ext_control' };
const file = process.argv[2]!;
const limit = Number(process.argv[3] ?? 25);
const d = parseDump(new Uint8Array(readFileSync(file)));
const t = SPEC.tables[KIND_TABLE[d.kind]!];
console.log(`${file.split('/').pop()}  kind=${d.kind}  data=${d.data.length}B`);
for (const f of t.fields.filter((x) => !isParam(x) && x.kind === 'name')) {
  const s = f as { byte: number; end: number; name?: string };
  console.log(`  NAME(${s.byte}-${s.end}) = "${String.fromCharCode(...d.data.slice(s.byte, s.end + 1))}"`);
}
let n = 0;
for (const f of t.fields.filter(isParam) as ParamField[]) {
  if (n++ >= limit) break;
  const raw = getRaw(d.data, f);
  const v = 'signed' in f.ui && (f.ui as { signed: boolean }).signed ? toSigned(raw, f.width) : raw;
  let shown: string | number = v;
  if (f.ui.type === 'enum') shown = `${v} = ${f.ui.options.find((o) => o[0] === raw)?.[1] ?? '??'}`;
  console.log(`  ${f.id.padEnd(9)} ${f.section.slice(0, 28).padEnd(28)} ${f.name.padEnd(26)} ${shown}`);
}
