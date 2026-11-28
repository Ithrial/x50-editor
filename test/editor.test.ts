import { describe, expect, it } from 'vitest';
import { PatchEditor, type Change } from '../src/core/editor';
import { newPatch, patchName } from '../src/core/model';
import { SPEC, isParam, type ParamField } from '../src/core/spec';
import { FX_SLOTS, getEffect, paramMax, paramMin, readEffectParam } from '../src/core/effects';

const progFields = SPEC.tables.program.fields.filter(isParam) as ParamField[];
const byId = (id: string) => progFields.find((f) => f.id === id)!;
const seeded = () => { const p = newPatch('program', 0); p.data.forEach((_, i) => (p.data[i] = (i * 29 + 5) & 0xff)); return p; };
const clock = () => { let t = 0; return { now: () => t, tick: (ms: number) => (t += ms) }; };

describe('PatchEditor', () => {
  it('edits, undoes and redoes a field exactly', () => {
    const e = new PatchEditor(seeded());
    const f = byId('1:96');                       // TEMPO
    const orig = e.getField(f), before = e.data.slice();
    expect(e.setField(f, 130)).toBe(true);
    expect(e.getField(f)).toBe(130); expect(e.dirty).toBe(true);
    expect(e.undo()).toBe(true);
    expect(e.data).toEqual(before); expect(e.getField(f)).toBe(orig); expect(e.dirty).toBe(false);
    expect(e.redo()).toBe(true); expect(e.getField(f)).toBe(130);
  });
  it('no-op edits create no history; bad values throw and leave data alone', () => {
    const e = new PatchEditor(seeded());
    const f = byId('1:96'), cur = e.getField(f), snap = e.data.slice();
    expect(e.setField(f, cur)).toBe(false); expect(e.canUndo).toBe(false);
    expect(() => e.setField(f, 256)).toThrow(RangeError); expect(() => e.setField(f, -1)).toThrow(RangeError);
    expect(() => e.setField(f, 1.5)).toThrow(RangeError);
    expect(e.data).toEqual(snap);
  });
  it('handles signed fields in natural units', () => {
    const f = progFields.find((x) => (x.ui as { signed?: boolean }).signed && x.width === 8)!;
    const e = new PatchEditor(seeded());
    e.setField(f, -5); expect(e.getField(f)).toBe(-5);
    e.setField(f, 12); expect(e.getField(f)).toBe(12);
    expect(() => e.setField(f, 128)).toThrow(RangeError);
  });
  it('coalesces a drag into one undo step, but not across the time window or different fields', () => {
    const c = clock(); const e = new PatchEditor(seeded(), { now: c.now, coalesceMs: 500 });
    const f = byId('1:96'), g = progFields.find((x) => x.byte === 120 && x.width >= 7)!;
    const start = e.data.slice();
    for (const v of [100, 101, 102, 103]) { e.setField(f, v, { coalesce: true }); c.tick(50); }
    expect(e.canUndo).toBe(true); e.undo(); expect(e.data).toEqual(start); expect(e.canUndo).toBe(false);
    e.redo(); e.setField(f, 50, { coalesce: true }); c.tick(5000); e.setField(f, 51, { coalesce: true });   // outside window
    e.setField(g, 3, { coalesce: true });                                                                   // different field
    e.undo(); expect(e.getField(g)).not.toBe(3); expect(e.getField(f)).toBe(51);
    e.undo(); expect(e.getField(f)).toBe(50);
  });
  it('dragging a value away and back leaves no history and not dirty', () => {
    const c = clock(); const e = new PatchEditor(seeded(), { now: c.now });
    const f = byId('1:96'), o = e.getField(f);
    e.setField(f, o + 9, { coalesce: true }); c.tick(10); e.setField(f, o, { coalesce: true });
    expect(e.dirty).toBe(false); expect(e.canUndo).toBe(false);
  });
  it('a new edit clears redo', () => {
    const e = new PatchEditor(seeded()); const f = byId('1:96');
    e.setField(f, 10); e.undo(); expect(e.canRedo).toBe(true); e.setField(f, 11); expect(e.canRedo).toBe(false);
  });
  it('renames patches', () => {
    const e = new PatchEditor(seeded());
    e.setName('Warm Pad'); expect(patchName(e.patch)).toBe('Warm Pad');
    expect(() => e.setName('日本')).toThrow(RangeError); expect(patchName(e.patch)).toBe('Warm Pad');
    e.undo(); expect(e.dirty).toBe(false);
  });
  it('emits changes with the edited bytes, the field, and inverse edits on undo', () => {
    const e = new PatchEditor(seeded()); const seen: Change[] = []; const off = e.subscribe((c) => seen.push(c));
    const f = byId('1:96'), o = e.getField(f);
    e.setField(f, o + 1); e.undo(); off(); e.setField(f, o + 2);
    expect(seen).toHaveLength(2);
    expect(seen[0]).toMatchObject({ source: 'edit', field: f, edits: [{ offset: 96, after: o + 1 }] });
    expect(seen[1]).toMatchObject({ source: 'undo', edits: [{ offset: 96, before: o + 1, after: o }] });
  });
  it('markSaved / revert', () => {
    const e = new PatchEditor(seeded()); const f = byId('1:96'), o = e.getField(f);
    e.setField(f, 77); e.markSaved(); expect(e.dirty).toBe(false);
    e.setField(f, 78); expect(e.dirty).toBe(true);
    expect(e.revert()).toBe(true); expect(e.getField(f)).toBe(77); expect(e.dirty).toBe(false);
    e.undo(); expect(e.getField(f)).toBe(78); e.undo(); e.undo(); expect(e.getField(f)).toBe(o);
  });
  it('edits effect parameters and rejects illegal ones', () => {
    const e = new PatchEditor(seeded());
    e.setEffectType('ifx', 2);
    const p = getEffect(2)!.params.find((x) => x.name === 'Output Level')!;
    e.setEffectParam('ifx', p, 42);
    expect(readEffectParam(e.data, FX_SLOTS.ifx.base, p)).toBe(42);
    expect(() => e.setEffectParam('ifx', p, 101)).toThrow(RangeError);
    expect(readEffectParam(e.data, FX_SLOTS.ifx.base, p)).toBe(42);
  });
  it('switching effect type never leaves a parameter outside its legal range, and is one undo step', () => {
    for (let id = 0; id <= 89; id++) for (const slot of ['ifx', 'mfx1', 'mfx2'] as const) {
      const e = new PatchEditor(seeded()), before = e.data.slice();
      e.setEffectType(slot, id);
      for (const p of getEffect(id)?.params ?? []) {
        const v = readEffectParam(e.data, FX_SLOTS[slot].base, p);
        expect(v >= paramMin(p) && v <= paramMax(p), `type ${id} ${slot} ${p.name}=${v}`).toBe(true);
      }
      expect(e.data[FX_SLOTS[slot].typeByte]).toBe(id);
      e.undo(); expect(e.data, `type ${id}`).toEqual(before);
    }
    expect(() => new PatchEditor(seeded()).setEffectType('ifx', 90)).toThrow(RangeError);
  });
  it('random edit sequence: undo-all restores the original, redo-all restores the final', () => {
    let s = 7; const rnd = (n: number) => ((s = (s * 1103515245 + 12345) & 0x7fffffff) >> 4) % n;
    const e = new PatchEditor(seeded(), { coalesceMs: 0 });
    const start = e.data.slice();
    const sample = progFields.filter((f) => f.ui.type !== 'raw').slice(0, 300);
    for (let i = 0; i < 400; i++) {
      const f = sample[rnd(sample.length)]!;
      const signed = (f.ui as { signed?: boolean }).signed, w = f.width;
      const v = signed ? rnd(2 ** w) - 2 ** (w - 1) : rnd(2 ** w);
      e.setField(f, v);
      if (i % 7 === 0) e.undo();
      if (i % 11 === 0) e.redo();
    }
    while (e.redo());                       // flush a redo left pending by the loop, then snapshot
    const final = e.data.slice();
    while (e.undo()); expect(e.data).toEqual(start); expect(e.dirty).toBe(false);
    while (e.redo()); expect(e.data).toEqual(final);
  });
});
