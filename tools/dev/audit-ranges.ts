// Dev audit: every field of every object in the full backup must hold a value its spec descriptor allows.
// Prints violations grouped by field. Exit 1 if any.
import { readFileSync } from 'node:fs';
import { Library, KIND_TABLE, type PatchKind } from '../../src/core/model';
import { SPEC, isParam, type ParamField } from '../../src/core/spec';
import { getRaw } from '../../src/core/fields';
import { fieldValueOk } from '../../src/core/validate';

const lib = Library.fromSyx(new Uint8Array(readFileSync(process.argv[2] ?? 'captures/private/2026-11-27-FULL-BACKUP/x50-all-data.syx')));
const bad = new Map<string, { n: number; example: string; spec: string }>();
let checked = 0;
for (const kind of ['program', 'combination', 'multi', 'drumkit', 'arpPattern', 'global'] as PatchKind[]) {
  const fields = SPEC.tables[KIND_TABLE[kind]].fields.filter(isParam) as ParamField[];
  const patches = kind === 'global' ? [lib.get('global', 0)!] : lib.list(kind);
  for (const p of patches) for (const f of fields) {
    const raw = getRaw(p.data, f); checked++;
    const ok = fieldValueOk(f, raw); const spec = f.ui.type;
    if (!ok) {
      const k = `${kind} ${f.id}${f.repeat ? '#' + f.repeat : ''} ${f.name}`;
      const e = bad.get(k) ?? { n: 0, example: `${p.index}:raw=${raw}`, spec };
      e.n++; bad.set(k, e);
    }
  }
}
console.log(`checked ${checked} field values; violating fields: ${bad.size}; violating values: ${[...bad.values()].reduce((a, b) => a + b.n, 0)}`);
for (const [k, v] of [...bad.entries()].sort((a, b) => b[1].n - a[1].n).slice(0, 400)) console.log(`  ${String(v.n).padStart(5)}  ${k}   e.g. slot ${v.example}   spec: ${v.spec}`);
process.exit(bad.size ? 1 : 0);
