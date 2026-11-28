import raw from '../generated/spec.json';

export type TableName = 'program' | 'combination' | 'multi' | 'global' | 'drumkit' | 'arp_pattern' | 'ext_control';

export type Ui =
  | { type: 'enum'; options: [number, string][] }
  | { type: 'num'; min: number; max: number; signed: boolean; scale?: number; offset?: number; unit?: string; hint?: string; specials?: [number, string][] }
  | { type: 'note'; min: number; max: number; signed: boolean }
  | { type: 'piecewise'; unit: string; segments: number[][]; special?: [number, string][]; signed?: boolean }
  | { type: 'effectType'; max: number }
  | { type: 'bitflags'; labels: string[] }
  | { type: 'raw'; min: number; max: number; lookup?: string };

export interface ParamField {
  id: string; byte: number; section: string; name: string; width: number; ui: Ui;
  nbytes?: number; bits?: [number, number]; bitsMsb?: [number, number];
  para?: number[] | { idx: string; sub: number; index: number }; device?: 'X50' | 'microX'; repeat?: number;
}
export interface SpanField { byte: number; end: number; section: string; kind: 'name' | 'fx' | 'reserved' | 'raw'; name?: string; paraId?: number; repeat?: number }
export type AnyField = ParamField | SpanField;
export interface TableSpec { id: number; size: number; fields: AnyField[]; errata: unknown[]; notes: string[] }

export const SPEC = raw as unknown as { schema: number; source: string; tables: Record<TableName, TableSpec> };
export const isParam = (f: AnyField): f is ParamField => 'ui' in f;
