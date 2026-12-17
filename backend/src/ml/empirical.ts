import type { KeyValueStore } from "../history/kv.js";
import type { LineObservation } from "../history/types.js";
import { isShinkansenLine, LINES, type LineId } from "../types.js";
import { isHoliday } from "./calendar.js";
import {
  addPattern,
  BASE_SHAPE,
  binMask,
  fitCensoredMultinomial,
  type DelayInterval,
  mergePatterns,
  N_BINS,
  type PatternCounts,
  windowInterval,
} from "./distribution.js";
import { LABEL_WINDOW_BEFORE_MIN, LABEL_WINDOW_MIN, lastAtOrBefore, MAX_GAP_MIN } from "./labels.js";
import { DAY_MS, jst, MIN_MS } from "./time.js";
import type { HistoryReader } from "./types.js";

/**
 * Empirical delay prior for every line (the commuter lines' distribution until wave 2's model, and the
 * within-class shape for the Shinkansen ordinal classes).
 *
 * Data: the worst delay in [t - 5, t + 30 min] on a 30-min grid (non-overlapping windows), from the history's
 * line rows, as an interval (most rows only say "below the operator's reporting threshold"). Cells are
 * line x JST hour x day type (working day / weekend or holiday).
 *
 * Smoothing: pseudo-Bayes shrinkage of sparse multinomial cells towards a log-linear main-effects fit
 * (Bishop, Fienberg & Holland 1975, "Discrete Multivariate Analysis", ch. 12; Fienberg & Holland 1973,
 * JASA 68:683), implemented as Dirichlet priors on each level, each fitted with the censored-data EM in
 * distribution.ts:
 *   1. network(h, d): all lines of the group (Shinkansen, or all 39 commuter lines) in hour h and day type d,
 *      shrunk towards BASE_SHAPE with kappa = 20 pseudo-windows;
 *   2. network(all) and line(all hours), shrunk towards BASE_SHAPE and network(all) respectively;
 *   3. cell(line, h, d), shrunk towards m proportional to line(k) * network(h, d)(k) / network(all)(k): the
 *      line's own level times the network's time-of-day profile (a main-effects model, no interaction).
 * With no data at all every level equals BASE_SHAPE, the device's fallback shape.
 */
export const EMPIRICAL_VERSION = "empirical-v1";
export const EMPIRICAL_STEP_MIN = 30;
export const EMPIRICAL_DAYS = 56;
export const KAPPA_NETWORK = 20;
export const KAPPA_LINE = 20;
export const KAPPA_CELL = 20;
export const EMPIRICAL_KV_KEY = "ml:empirical:v1";

export type DayType = "work" | "off";
export function dayType(t: number): DayType {
  const p = jst(t);
  return p.weekday === 0 || p.weekday === 6 || isHoliday(t) ? "off" : "work";
}
export const cellKey = (line: LineId, hour: number, dt: DayType) => `${line}|${hour}|${dt}`;

export interface EmpiricalCounts {
  version: string;
  builtAt: string;
  from: string;
  to: string;
  stepMin: number;
  /** Windows with a known interval. */
  windows: number;
  /** cellKey -> pattern counts (bin mask -> windows). */
  cells: Record<string, PatternCounts>;
}

export function emptyCounts(from: Date, to: Date, builtAt: Date): EmpiricalCounts {
  return { version: EMPIRICAL_VERSION, builtAt: builtAt.toISOString(), from: from.toISOString(), to: to.toISOString(), stepMin: EMPIRICAL_STEP_MIN, windows: 0, cells: {} };
}

/**
 * Turns a time-ordered stream of line rows into grid windows without holding the history in memory:
 * per line it keeps only the rows still needed for open windows (a few hours at most).
 */
export class WindowStream {
  private readonly buf = new Map<LineId, { t: number; row: LineObservation }[]>();
  private readonly next = new Map<LineId, number>();
  private readonly stepMs: number;

  constructor(
    private readonly from: number,
    private readonly to: number,
    private readonly onWindow: (line: LineId, t: number, iv: DelayInterval | null) => void,
    stepMin = EMPIRICAL_STEP_MIN,
  ) {
    this.stepMs = stepMin * MIN_MS;
  }

  push(row: LineObservation): void {
    const t = Date.parse(row.observedAt);
    const line = row.line;
    let list = this.buf.get(line);
    if (!list) this.buf.set(line, (list = []));
    if (list.length && list[list.length - 1]!.t > t) list.sort((a, b) => a.t - b.t);
    list.push({ t, row });
    // Rows arrive in time order: every window that ended strictly before t is complete.
    this.flush(line, t - 1);
  }

  /** Close every remaining window that ends by `until`. */
  finish(until = this.to): void {
    for (const line of this.buf.keys()) this.flush(line, until);
  }

  private flush(line: LineId, knownThrough: number): void {
    const list = this.buf.get(line)!;
    let g = this.next.get(line) ?? Math.ceil(this.from / this.stepMs) * this.stepMs;
    const end = LABEL_WINDOW_MIN * MIN_MS;
    while (g + end <= knownThrough && g + end <= this.to) {
      this.onWindow(line, g, windowInterval(line, list, g));
      g += this.stepMs;
    }
    this.next.set(line, g);
    // Keep the last row at or before the next window's start (minus the allowed gap) and everything after.
    const keepFrom = lastAtOrBefore(list, g - (LABEL_WINDOW_BEFORE_MIN + MAX_GAP_MIN) * MIN_MS);
    if (keepFrom > 0) list.splice(0, keepFrom);
  }
}

/** Count windows per cell from the history store (streams; memory stays flat). */
export async function buildEmpiricalCounts(history: Pick<HistoryReader, "iterate">, from: Date, to: Date, now = new Date()): Promise<EmpiricalCounts> {
  const out = emptyCounts(from, to, now);
  const stream = new WindowStream(from.getTime(), to.getTime(), (line, t, iv) => {
    if (!iv) return;
    const p = jst(t);
    const key = cellKey(line, p.hour, dayType(t));
    addPattern((out.cells[key] ??= {}), binMask(iv));
    out.windows++;
  });
  for await (const rec of history.iterate({ from: new Date(from.getTime() - (MAX_GAP_MIN + 10) * MIN_MS), to }, { types: ["line"], batchSize: 5000 })) {
    if (rec.type === "line") stream.push(rec.row);
  }
  stream.finish(to.getTime());
  return out;
}

type Group = "shinkansen" | "commuter";
const groupOf = (line: LineId): Group => (isShinkansenLine(line) ? "shinkansen" : "commuter");

/** Smoothed six-bin distributions per cell (see the file comment). Cheap to build; cells are memoized. */
export class EmpiricalPrior {
  readonly counts: EmpiricalCounts | null;
  private readonly netCell = new Map<string, number[]>();
  private readonly netAll = new Map<Group, number[]>();
  private readonly lineAll = new Map<LineId, number[]>();
  private readonly cellCache = new Map<string, number[]>();

  constructor(counts: EmpiricalCounts | null) {
    this.counts = counts;
    const cells = counts?.cells ?? {};
    const netCellCounts = new Map<string, PatternCounts>();
    const netAllCounts = new Map<Group, PatternCounts>();
    const lineCounts = new Map<LineId, PatternCounts>();
    for (const [key, c] of Object.entries(cells)) {
      const [line, hour, dt] = key.split("|") as [LineId, string, DayType];
      if (!(LINES as readonly string[]).includes(line)) continue;
      const g = groupOf(line);
      const nk = `${g}|${hour}|${dt}`;
      mergePatterns(netCellCounts.get(nk) ?? (netCellCounts.set(nk, {}), netCellCounts.get(nk)!), c);
      mergePatterns(netAllCounts.get(g) ?? (netAllCounts.set(g, {}), netAllCounts.get(g)!), c);
      mergePatterns(lineCounts.get(line) ?? (lineCounts.set(line, {}), lineCounts.get(line)!), c);
    }
    for (const g of ["shinkansen", "commuter"] as Group[]) this.netAll.set(g, fitCensoredMultinomial(netAllCounts.get(g) ?? {}, BASE_SHAPE, KAPPA_NETWORK));
    for (const [k, c] of netCellCounts) this.netCell.set(k, fitCensoredMultinomial(c, BASE_SHAPE, KAPPA_NETWORK));
    for (const line of LINES) this.lineAll.set(line, fitCensoredMultinomial(lineCounts.get(line) ?? {}, this.netAll.get(groupOf(line))!, KAPPA_LINE));
  }

  get version(): string {
    return EMPIRICAL_VERSION;
  }

  /** Windows behind the estimate for this cell (0 = pure prior). */
  cellWindows(line: LineId, at: Date): number {
    const p = jst(at);
    const c = this.counts?.cells[cellKey(line, p.hour, dayType(at.getTime()))] ?? {};
    return Object.values(c).reduce((s, n) => s + n, 0);
  }

  /** Six-bin distribution for trains on `line` around `at`. */
  distribution(line: LineId, at: Date): number[] {
    const p = jst(at);
    const dt = dayType(at.getTime());
    const key = cellKey(line, p.hour, dt);
    const hit = this.cellCache.get(key);
    if (hit) return hit;
    const g = groupOf(line);
    const all = this.netAll.get(g)!;
    const net = this.netCell.get(`${g}|${p.hour}|${dt}`) ?? all;
    const lineP = this.lineAll.get(line)!;
    const m = new Array<number>(N_BINS);
    for (let k = 0; k < N_BINS; k++) m[k] = all[k]! > 0 ? (lineP[k]! * net[k]!) / all[k]! : lineP[k]!;
    const res = fitCensoredMultinomial(this.counts?.cells[key] ?? {}, m, KAPPA_CELL);
    this.cellCache.set(key, res);
    return res;
  }
}

/** Load the counts from the KV store, rebuilding from history when missing or older than maxAgeMs. */
export async function loadOrBuildEmpirical(
  deps: { history: Pick<HistoryReader, "iterate">; kv: KeyValueStore | null; now: () => Date; logger?: Pick<Console, "log" | "warn"> },
  opts: { maxAgeMs?: number; force?: boolean; days?: number } = {},
): Promise<EmpiricalCounts> {
  const now = deps.now();
  if (!opts.force && deps.kv) {
    try {
      const c = await deps.kv.get<EmpiricalCounts>(EMPIRICAL_KV_KEY);
      if (c && c.version === EMPIRICAL_VERSION && now.getTime() - Date.parse(c.builtAt) < (opts.maxAgeMs ?? DAY_MS)) return c;
    } catch (err) {
      deps.logger?.warn(`[ml] cannot read empirical prior: ${(err as Error)?.message ?? err}`);
    }
  }
  const started = Date.now();
  const counts = await buildEmpiricalCounts(deps.history, new Date(now.getTime() - (opts.days ?? EMPIRICAL_DAYS) * DAY_MS), now, now);
  deps.logger?.log(`[ml] empirical prior: ${counts.windows} windows in ${Object.keys(counts.cells).length} cells (${Date.now() - started} ms)`);
  if (deps.kv) await deps.kv.put(EMPIRICAL_KV_KEY, counts).catch((err) => deps.logger?.warn(`[ml] cannot store empirical prior: ${(err as Error)?.message ?? err}`));
  return counts;
}
