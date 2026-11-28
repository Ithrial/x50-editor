import { getRaw, setRaw, toSigned, fromSigned, widthOf } from './fields';
import { FX_SLOTS, getEffect, paramMax, paramMin, readEffectParam, writeEffectParam, type EffectParam, type FxSlot } from './effects';
import { NAME_LEN, clonePatch, encodeName, patchesEqual, type Patch } from './model';
import type { ParamField } from './spec';

/** One changed byte. Every edit — field, effect parameter, name, effect-type switch — reduces to these. */
export interface ByteEdit { offset: number; before: number; after: number }

export interface Change {
  label: string;
  edits: ByteEdit[];
  /** set when the change is one ParamField (lets a transport send a PARAMETER CHANGE) */
  field?: ParamField;
  /** set for an effect parameter / type change */
  effect?: { slot: FxSlot; param?: EffectParam; typeChanged?: boolean };
  source: 'edit' | 'undo' | 'redo' | 'revert';
}
export type Listener = (c: Change) => void;

interface Step { label: string; edits: ByteEdit[]; key?: string; at: number }

export interface EditorOptions {
  /** consecutive edits with the same key inside this window merge into one undo step (slider drags) */
  coalesceMs?: number;
  maxHistory?: number;
  now?: () => number;
}

/** Edits one patch in memory, with undo/redo. Knows nothing about MIDI: a transport subscribes to changes. */
export class PatchEditor {
  readonly patch: Patch;
  private saved: Patch;
  private undoStack: Step[] = [];
  private redoStack: Step[] = [];
  private listeners = new Set<Listener>();
  private readonly coalesceMs: number;
  private readonly maxHistory: number;
  private readonly now: () => number;

  constructor(patch: Patch, opts: EditorOptions = {}) {
    this.patch = clonePatch(patch);
    this.saved = clonePatch(patch);
    this.coalesceMs = opts.coalesceMs ?? 600;
    this.maxHistory = opts.maxHistory ?? 500;
    this.now = opts.now ?? (() => Date.now());
  }

  get data(): Uint8Array { return this.patch.data; }
  get canUndo(): boolean { return this.undoStack.length > 0; }
  get canRedo(): boolean { return this.redoStack.length > 0; }
  get undoLabel(): string | undefined { return this.undoStack.at(-1)?.label; }
  get redoLabel(): string | undefined { return this.redoStack.at(-1)?.label; }
  /** true when the data differs from the last saved/loaded state (undoing back to it clears this) */
  get dirty(): boolean { return !patchesEqual(this.patch, this.saved); }

  subscribe(fn: Listener): () => void { this.listeners.add(fn); return () => this.listeners.delete(fn); }
  private emit(c: Change) { for (const l of this.listeners) l(c); }

  // --- reading ---------------------------------------------------------------------------------

  /** Field value in natural units: signed fields are returned negative when appropriate. */
  getField(f: ParamField): number {
    const raw = getRaw(this.data, f);
    return fieldIsSigned(f) ? toSigned(raw, widthOf(f)) : raw;
  }

  // --- editing ---------------------------------------------------------------------------------

  /** Set a field by natural value. Throws RangeError if outside what the field's width can hold. */
  setField(f: ParamField, value: number, opts: { coalesce?: boolean } = {}): boolean {
    const w = widthOf(f), signed = fieldIsSigned(f);
    const min = signed ? -(2 ** (w - 1)) : 0, max = signed ? 2 ** (w - 1) - 1 : 2 ** w - 1;
    if (!Number.isInteger(value) || value < min || value > max) throw new RangeError(`${f.name}: ${value} outside ${min}..${max}`);
    const prev = this.data.slice();
    setRaw(this.data, f, signed ? fromSigned(value, w) : value);
    return this.commit(prev, `Edit ${f.name}`, opts.coalesce ? `field:${f.id}:${f.repeat ?? 0}` : undefined, { field: f });
  }

  setEffectParam(slot: FxSlot, p: EffectParam, value: number, opts: { coalesce?: boolean } = {}): boolean {
    const prev = this.data.slice();
    writeEffectParam(this.data, FX_SLOTS[slot].base, p, value); // throws RangeError if illegal (data untouched)
    return this.commit(prev, `Edit ${FX_SLOTS[slot].label}: ${p.name}`, opts.coalesce ? `fx:${slot}:${p.sub}` : undefined, { effect: { slot, param: p } });
  }

  /**
   * Switch an effect type. Korg doesn't publish default parameter sets, so parameters that would fall outside
   * the new effect's legal range are reset (0 if legal, else the minimum) — never left invalid.
   */
  setEffectType(slot: FxSlot, id: number): boolean {
    if (!Number.isInteger(id) || id < 0 || id > 89) throw new RangeError(`effect type ${id} does not exist on the X50`);
    const prev = this.data.slice();
    const s = FX_SLOTS[slot];
    this.data[s.typeByte] = id;
    for (const p of getEffect(id)?.params ?? []) {
      const v = readEffectParam(this.data, s.base, p);
      if (v < paramMin(p) || v > paramMax(p)) writeEffectParam(this.data, s.base, p, 0 >= paramMin(p) && 0 <= paramMax(p) ? 0 : paramMin(p));
    }
    return this.commit(prev, `Change ${s.label} type`, undefined, { effect: { slot, typeChanged: true } });
  }

  setName(name: string): boolean {
    const bytes = encodeName(name);
    const prev = this.data.slice();
    this.data.set(bytes.subarray(0, NAME_LEN), 0);
    return this.commit(prev, 'Rename', 'name');
  }

  /** Low-level: write raw bytes (used by tests and bulk operations). */
  setBytes(offset: number, bytes: ArrayLike<number>, label = 'Edit bytes'): boolean {
    if (offset < 0 || offset + bytes.length > this.data.length) throw new RangeError('byte range outside the patch');
    const prev = this.data.slice();
    for (let i = 0; i < bytes.length; i++) this.data[offset + i] = bytes[i]!;
    return this.commit(prev, label);
  }

  private commit(prev: Uint8Array, label: string, key?: string, extra: Partial<Change> = {}): boolean {
    const edits: ByteEdit[] = [];
    for (let i = 0; i < prev.length; i++) if (prev[i] !== this.data[i]) edits.push({ offset: i, before: prev[i]!, after: this.data[i]! });
    if (edits.length === 0) return false;
    const t = this.now();
    const top = this.undoStack.at(-1);
    if (key && top && top.key === key && t - top.at <= this.coalesceMs && this.redoStack.length === 0) {
      // merge: keep the earliest `before` for each byte, drop bytes that returned to their original value
      const m = new Map(top.edits.map((e) => [e.offset, e]));
      for (const e of edits) { const o = m.get(e.offset); m.set(e.offset, o ? { offset: e.offset, before: o.before, after: e.after } : e); }
      top.edits = [...m.values()].filter((e) => e.before !== e.after).sort((a, b) => a.offset - b.offset);
      top.at = t;
      if (top.edits.length === 0) this.undoStack.pop();
    } else {
      this.undoStack.push({ label, edits, key, at: t });
      if (this.undoStack.length > this.maxHistory) this.undoStack.shift();
    }
    this.redoStack = [];
    this.emit({ label, edits, source: 'edit', ...extra });
    return true;
  }

  // --- history ---------------------------------------------------------------------------------

  undo(): boolean {
    const s = this.undoStack.pop();
    if (!s) return false;
    const inv = s.edits.map((e) => ({ offset: e.offset, before: e.after, after: e.before }));
    for (const e of inv) this.data[e.offset] = e.after;
    this.redoStack.push(s);
    this.emit({ label: `Undo ${s.label}`, edits: inv, source: 'undo' });
    return true;
  }

  redo(): boolean {
    const s = this.redoStack.pop();
    if (!s) return false;
    for (const e of s.edits) this.data[e.offset] = e.after;
    s.key = undefined; // a redone step never coalesces with later edits
    this.undoStack.push(s);
    this.emit({ label: `Redo ${s.label}`, edits: s.edits, source: 'redo' });
    return true;
  }

  /** Mark the current data as saved (clears `dirty`). History is kept. */
  markSaved(): void { this.saved = clonePatch(this.patch); }

  /** Return to the last saved state as a single undoable step. */
  revert(): boolean {
    const prev = this.data.slice();
    this.data.set(this.saved.data);
    const edits: ByteEdit[] = [];
    for (let i = 0; i < prev.length; i++) if (prev[i] !== this.data[i]) edits.push({ offset: i, before: prev[i]!, after: this.data[i]! });
    if (!edits.length) return false;
    this.undoStack.push({ label: 'Revert', edits, at: this.now() });
    this.redoStack = [];
    this.emit({ label: 'Revert', edits, source: 'revert' });
    return true;
  }
}

/** Whether the generated spec treats this field as signed (num/piecewise/note descriptors carry the flag). */
export function fieldIsSigned(f: ParamField): boolean {
  const ui = f.ui as { signed?: boolean };
  return ui.signed === true;
}
