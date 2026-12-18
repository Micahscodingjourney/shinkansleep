import { isLineId, type LineId } from "../../types.js";
import { MIN_MS } from "../time.js";
import type { Network } from "./network.js";
import { HORIZONS_MIN, NUM_FEATURES, STEP_MIN, TARGET_DELAY_MIN, WINDOW_STEPS } from "./types.js";

/**
 * The network state on a 15-minute grid, and the model's inputs and targets built from it. Mirrors
 * `forecast/shinkansleep_forecast/graph/data.py` exactly (same feature order, scaling and missing-data rules).
 *
 * Sources: the admin history export (`line,t,maxDelayMin,kind`, one row per line and bin with a known state)
 * and its positions sibling (`line,t,station,maxDelayMin,trains`, one row per line, catalog station and bin
 * with at least one train there).
 */

export const STEP_MS = STEP_MIN * MIN_MS;
const KIND_CODE = { normal: 0, notice: 1, delayed: 2, suspended: 3 } as const;
export type KindName = keyof typeof KIND_CODE;

export class StateGrid {
  /** Bin start of index 0 (epoch ms, aligned to 15 min). */
  readonly t0: number;
  readonly nBins: number;
  /** [line][bin] max delay lower bound (minutes); NaN = unknown. */
  readonly lineDelay: Float32Array;
  /** [line][bin] kind code 0..3; -1 = unknown. */
  readonly lineKind: Int8Array;
  /** [node][bin] max train delay at the node (minutes); NaN = no train there. */
  readonly nodeDelay: Float32Array;
  /** [line][bin] 1 when the line had any position rows in the bin. */
  readonly linePos: Uint8Array;

  constructor(
    readonly net: Network,
    from: number,
    nBins: number,
  ) {
    this.t0 = Math.floor(from / STEP_MS) * STEP_MS;
    this.nBins = nBins;
    const L = net.lines.length;
    this.lineDelay = new Float32Array(L * nBins).fill(NaN);
    this.lineKind = new Int8Array(L * nBins).fill(-1);
    this.nodeDelay = new Float32Array(net.numNodes * nBins).fill(NaN);
    this.linePos = new Uint8Array(L * nBins);
  }

  bin(t: number): number {
    return Math.floor((t - this.t0) / STEP_MS);
  }

  setLine(line: LineId, t: number, maxDelayMin: number, kind: KindName): void {
    const li = this.net.lineIndex.get(line);
    const b = this.bin(t);
    if (li === undefined || b < 0 || b >= this.nBins || !Number.isFinite(maxDelayMin)) return;
    this.lineDelay[li * this.nBins + b] = Math.max(0, maxDelayMin);
    this.lineKind[li * this.nBins + b] = KIND_CODE[kind];
  }

  setNode(line: LineId, station: string, t: number, maxDelayMin: number): void {
    const li = this.net.lineIndex.get(line);
    const b = this.bin(t);
    if (li === undefined || b < 0 || b >= this.nBins) return;
    this.linePos[li * this.nBins + b] = 1;
    const ni = this.net.nodeIndex.get(`${line}:${station}`);
    if (ni === undefined || !Number.isFinite(maxDelayMin)) return;
    const k = ni * this.nBins + b;
    const prev = this.nodeDelay[k]!;
    this.nodeDelay[k] = Number.isNaN(prev) ? Math.max(0, maxDelayMin) : Math.max(prev, maxDelayMin);
  }

  /** Line state in bin b: delay (NaN unknown) and kind (-1 unknown). */
  line(li: number, b: number): { delay: number; kind: number } {
    if (b < 0 || b >= this.nBins) return { delay: NaN, kind: -1 };
    return { delay: this.lineDelay[li * this.nBins + b]!, kind: this.lineKind[li * this.nBins + b]! };
  }

  /** Is line li delayed >= TARGET_DELAY_MIN (or suspended) in bin b? null when unknown. */
  delayed(li: number, b: number): boolean | null {
    const s = this.line(li, b);
    if (s.kind < 0 || Number.isNaN(s.delay)) return null;
    return s.kind === KIND_CODE.suspended || s.delay >= TARGET_DELAY_MIN;
  }

  /**
   * Model input for the window ending at bin `b` (inclusive): WINDOW_STEPS arrays of [nodes x F], row-major.
   * Bins before the grid count as unknown.
   */
  features(b: number): Float64Array[] {
    const net = this.net;
    const N = net.numNodes;
    const out: Float64Array[] = [];
    for (let s = 0; s < WINDOW_STEPS; s++) {
      const bb = b - (WINDOW_STEPS - 1 - s);
      const x = new Float64Array(N * NUM_FEATURES);
      for (let i = 0; i < N; i++) {
        const li = net.nodeLine[i]!;
        const st = this.line(li, bb);
        const o = i * NUM_FEATURES;
        const known = st.kind >= 0 && !Number.isNaN(st.delay);
        x[o] = known ? Math.min(st.delay, 60) / 60 : 0;
        x[o + 1] = st.kind === KIND_CODE.suspended ? 1 : 0;
        x[o + 2] = known ? 0 : 1;
        const inGrid = bb >= 0 && bb < this.nBins;
        const nd = inGrid ? this.nodeDelay[i * this.nBins + bb]! : NaN;
        x[o + 3] = Number.isNaN(nd) ? 0 : Math.min(nd, 30) / 30;
        x[o + 4] = inGrid && this.linePos[li * this.nBins + bb] ? 1 : 0;
        x[o + 5] = known && (st.kind === KIND_CODE.suspended || st.delay >= TARGET_DELAY_MIN) ? 1 : 0;
      }
      out.push(x);
    }
    return out;
  }

  /** Targets for origin bin b: [line][horizon] 1/0, null when the future state is unknown. */
  labels(b: number): (0 | 1 | null)[][] {
    return this.net.lines.map((_, li) =>
      HORIZONS_MIN.map((h) => {
        const d = this.delayed(li, b + h / STEP_MIN);
        return d === null ? null : d ? 1 : 0;
      }),
    );
  }
}

/** Parse the history export CSV (`line,t,maxDelayMin,kind`) into the grid. Unknown lines and bad rows are skipped. */
export function loadLineCsv(grid: StateGrid, csv: string): number {
  let n = 0;
  for (const raw of csv.split("\n")) {
    const parts = raw.trim().split(",");
    if (parts.length !== 4 || parts[0] === "line") continue;
    const [line, t, d, kind] = parts as [string, string, string, string];
    const ms = Date.parse(t);
    if (!isLineId(line) || !Number.isFinite(ms) || !(kind in KIND_CODE)) continue;
    grid.setLine(line, ms, Number(d), kind as KindName);
    n++;
  }
  return n;
}

/** Parse the positions export CSV (`line,t,station,maxDelayMin,trains`). */
export function loadPositionCsv(grid: StateGrid, csv: string): number {
  let n = 0;
  for (const raw of csv.split("\n")) {
    const parts = raw.trim().split(",");
    if (parts.length !== 5 || parts[0] === "line") continue;
    const [line, t, station, d] = parts as [string, string, string, string, string];
    const ms = Date.parse(t);
    if (!isLineId(line) || !Number.isFinite(ms)) continue;
    grid.setNode(line, station, ms, d === "" ? NaN : Number(d));
    n++;
  }
  return n;
}
