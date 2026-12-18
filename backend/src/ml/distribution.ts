import type { LineObservation } from "../history/types.js";
import { isShinkansenLine, JR_EAST_KANTO_LINES, type LineId, PRIVATE_LINES, SUBWAY_LINES } from "../types.js";
import { LABEL_WINDOW_BEFORE_MIN, LABEL_WINDOW_MIN, lastAtOrBefore, MAX_GAP_MIN } from "./labels.js";
import { CENSORED_LINES, CENSORED_SOURCES } from "./routePoints.js";
import { MIN_MS } from "./time.js";

/**
 * Six-bin delay distributions (docs/WAVE1.md section 2, `DelayDistribution` in Core/ConnectionOdds.swift):
 * [0,5) [5,10) [10,15) [15,30) [30,60) [60,inf or suspended). The quantity is the same one the ordinal model
 * predicts: the worst delay of trains on line L in the window [at - 5 min, at + 30 min] (ml/labels.ts).
 *
 * This file holds the pure parts: bins, what one history row says about the delay (an interval, because
 * most sources only say "normal" = below their reporting threshold), the window label as an interval, and
 * a censored-data multinomial fit (Turnbull's self-consistency EM with a Dirichlet prior).
 */

export const BIN_EDGES = [0, 5, 10, 15, 30, 60] as const;
export const N_BINS = BIN_EDGES.length;
/** Upper edge of bin k (exclusive); Infinity for the last bin. */
export const binUpper = (k: number): number => (k + 1 < N_BINS ? BIN_EDGES[k + 1]! : Infinity);

/** Bin of a delay in minutes (negative counts as 0). */
export function binOf(minutes: number): number {
  const m = Math.max(0, minutes);
  for (let k = N_BINS - 1; k >= 0; k--) if (m >= BIN_EDGES[k]!) return k;
  return 0;
}

/**
 * Fail-safe network shape (the same numbers as `DelayDistribution.fallback` on the device): mostly on time
 * with a fat tail. It is the base measure every empirical estimate is shrunk towards. Owner approved 2026-12-18 (judgement).
 */
export const BASE_SHAPE: readonly number[] = [0.8, 0.1, 0.04, 0.03, 0.02, 0.01];

/** Line families: the unit of pooling for priors, conformal calibration and clearance times. */
export type LineFamily = "shinkansen" | "jrEastKanto" | "subway" | "private";
export const LINE_FAMILIES: readonly LineFamily[] = ["shinkansen", "jrEastKanto", "subway", "private"];
export function lineFamily(line: LineId): LineFamily {
  if (isShinkansenLine(line)) return "shinkansen";
  if ((JR_EAST_KANTO_LINES as readonly string[]).includes(line)) return "jrEastKanto";
  if ((SUBWAY_LINES as readonly string[]).includes(line)) return "subway";
  if ((PRIVATE_LINES as readonly string[]).includes(line)) return "private";
  return "jrEastKanto";
}

/**
 * Commuter operators (JR East, Tokyo Metro, Toei, the private lines) publish delay information when a delay
 * of about 15 minutes or more occurs or is expected, so their "normal" means "below 15 min".
 */
export const COMMUTER_REPORT_MIN = 15;

/** Delay interval [lo, hi) in minutes (hi may be Infinity). */
export interface DelayInterval {
  lo: number;
  hi: number;
}

/**
 * Smallest delay a "delayed" row without minutes implies, and the bound "normal" implies, per line and source.
 * These must match the source's real reporting rule: the censored-data EM assumes coarsening at random, and a
 * bound that is too loose (e.g. "normal = below 10" for a source that already reports 5-minute delays) would
 * let the exactly reported small delays pull all of the censored mass into their bin.
 * JR Central: "delayed" once the median running train is >= 5 min late (providers/jrcentral.ts).
 */
function thresholds(line: LineId, source: string): { normalBelow: number; delayedFrom: number } {
  if (!isShinkansenLine(line)) return { normalBelow: COMMUTER_REPORT_MIN, delayedFrom: COMMUTER_REPORT_MIN };
  if (CENSORED_SOURCES.has(source)) return { normalBelow: 30, delayedFrom: 30 };
  if (source === "jrcentral") return { normalBelow: 5, delayedFrom: 5 };
  return { normalBelow: 10, delayedFrom: 10 };
}

/**
 * What one line row says about the delay, as an interval (null: unknown). Mirrors ml/labels.ts
 * `intervalOfLineRow` at minute resolution and for all 49 lines. Suspended counts as the last bin.
 */
export function intervalOfRow(line: LineId, row: Pick<LineObservation, "kind" | "delayMinutes" | "source">): DelayInterval | null {
  const th = thresholds(line, row.source);
  switch (row.kind) {
    case "unknown":
      return null;
    case "suspended":
      return { lo: 60, hi: Infinity };
    case "normal":
    case "notice":
      return { lo: 0, hi: th.normalBelow };
    case "delayed":
      if (row.delayMinutes !== null && Number.isFinite(row.delayMinutes)) {
        const d = Math.max(0, Math.round(row.delayMinutes));
        return { lo: d, hi: d + 1 };
      }
      return { lo: th.delayedFrom, hi: Infinity };
  }
}

/**
 * The worst delay in [t - 5, t + 30 min] as an interval, from one line's rows sorted by time (`{t, row}`):
 * Y = max_i Y_i lies in [max lo_i, max hi_i). Same missing-data rules as `labelFromSlice`: null when the
 * recorder was down (gap > MAX_GAP_MIN) or a row in the window is unknown.
 */
export function windowInterval(line: LineId, rows: readonly { t: number; row: Pick<LineObservation, "kind" | "delayMinutes" | "source"> }[], t: number): DelayInterval | null {
  if (!rows.length) return null;
  const start = t - LABEL_WINDOW_BEFORE_MIN * MIN_MS;
  const end = t + LABEL_WINDOW_MIN * MIN_MS;
  const first = lastAtOrBefore(rows, start);
  if (first < 0) return null;
  let lo = 0;
  let hi = 0;
  let prevT = rows[first]!.t;
  for (let i = first; i < rows.length && rows[i]!.t <= end; i++) {
    const r = rows[i]!;
    if (r.t - prevT > MAX_GAP_MIN * MIN_MS) return null;
    prevT = r.t;
    const iv = intervalOfRow(line, r.row);
    if (!iv) return null;
    lo = Math.max(lo, iv.lo);
    hi = Math.max(hi, iv.hi);
  }
  if (end - prevT > MAX_GAP_MIN * MIN_MS) return null;
  return { lo, hi };
}

/** Bitmask of the bins an interval overlaps (bin k = [a, b) overlaps [lo, hi) iff a < hi and b > lo). */
export function binMask(iv: DelayInterval): number {
  let m = 0;
  for (let k = 0; k < N_BINS; k++) if (BIN_EDGES[k]! < iv.hi && binUpper(k) > iv.lo) m |= 1 << k;
  return m || 1 << (N_BINS - 1);
}

/** Pattern counts: bin mask -> number of windows with that observed interval. */
export type PatternCounts = Record<number, number>;

export function addPattern(c: PatternCounts, mask: number, n = 1): void {
  c[mask] = (c[mask] ?? 0) + n;
}
export function mergePatterns(into: PatternCounts, from: PatternCounts): void {
  for (const [m, n] of Object.entries(from)) addPattern(into, Number(m), n);
}
export function patternTotal(c: PatternCounts): number {
  let s = 0;
  for (const n of Object.values(c)) s += n;
  return s;
}

const normalize = (p: number[]): number[] => {
  const s = p.reduce((a, b) => a + Math.max(0, b), 0);
  return s > 0 ? p.map((v) => Math.max(0, v) / s) : [...BASE_SHAPE];
};

/**
 * Dirichlet-smoothed NPMLE for interval-censored multinomial data.
 *
 * Observations are sets of bins (a "normal" commuter window says only "one of [0,5) [5,10) [10,15)").
 * Turnbull's self-consistency algorithm (Turnbull 1976, JRSS-B 38:290) is EM for this likelihood: the E-step
 * spreads each observation over its bins in proportion to the current p, the M-step re-estimates p. With a
 * Dirichlet(kappa * m + 1) prior the M-step becomes p_k = (E[n_k] + kappa m_k) / (N + kappa), i.e. this is EM
 * for the posterior mode (Dempster, Laird & Rubin 1977, section 4.4). Mass inside a bin set that the data
 * never splits (e.g. below 15 min on commuter lines) follows the prior mean m: the data cannot identify it.
 */
export function fitCensoredMultinomial(counts: PatternCounts, priorMean: readonly number[], kappa: number, opts: { iters?: number; tol?: number } = {}): number[] {
  const m = normalize([...priorMean]);
  const entries = Object.entries(counts).map(([k, n]) => [Number(k), n] as const).filter(([, n]) => n > 0);
  const N = entries.reduce((s, [, n]) => s + n, 0);
  if (N === 0) return m;
  let p = [...m];
  const iters = opts.iters ?? 200;
  const tol = opts.tol ?? 1e-10;
  for (let it = 0; it < iters; it++) {
    const e = new Array<number>(N_BINS).fill(0);
    for (const [mask, n] of entries) {
      let z = 0;
      for (let k = 0; k < N_BINS; k++) if (mask & (1 << k)) z += p[k]!;
      if (z <= 0) {
        // Prior and data disagree completely (p is zero on the whole set): spread uniformly over the set.
        const bits = [...Array(N_BINS).keys()].filter((k) => mask & (1 << k));
        for (const k of bits) e[k]! += n / bits.length;
        continue;
      }
      for (let k = 0; k < N_BINS; k++) if (mask & (1 << k)) e[k]! += (n * p[k]!) / z;
    }
    const next = e.map((v, k) => (v + kappa * m[k]!) / (N + kappa));
    const delta = next.reduce((s, v, k) => s + Math.abs(v - p[k]!), 0);
    p = next;
    if (delta < tol) break;
  }
  return normalize(p);
}

/** Cumulative F_k = P(Y < upper edge of bin k). */
export function cdf(p: readonly number[]): number[] {
  const out: number[] = [];
  let s = 0;
  for (const v of p) out.push((s += v));
  return out;
}

/**
 * Six bins from the ordinal model's exceedance probabilities P(>=10), P(>=15), P(>=30).
 * Classes: <10 -> bins 0-1, [10,15) -> bin 2, [15,30) -> bin 3, >=30 -> bins 4-5. Within-class shape:
 * `share5` = P([5,10) | <10) and `share60` = P([60,inf) | >=30), from the line's empirical prior (they default
 * to the base shape, 0.1/0.9 and 0.01/0.03). The ordinal probabilities are kept exactly: the shape only
 * splits classes, so P(>=10), P(>=15) and P(>=30) of the result equal the model's.
 */
export function binsFromThresholds(p10: number, p15: number, p30: number, shape: { share5: number; share60: number }): number[] {
  const c = (v: number) => Math.min(1, Math.max(0, v));
  const a30 = c(p30);
  const a15 = Math.max(a30, c(p15));
  const a10 = Math.max(a15, c(p10));
  const c0 = 1 - a10;
  return normalize([c0 * (1 - shape.share5), c0 * shape.share5, a10 - a15, a15 - a30, a30 * (1 - shape.share60), a30 * shape.share60]);
}

/** Within-class shares of a six-bin distribution (used to shape the ordinal classes). */
export function withinClassShares(p: readonly number[]): { share5: number; share60: number } {
  const s0 = p[0]! + p[1]!;
  const s3 = p[4]! + p[5]!;
  return { share5: s0 > 0 ? p[1]! / s0 : BASE_SHAPE[1]! / (BASE_SHAPE[0]! + BASE_SHAPE[1]!), share60: s3 > 0 ? p[5]! / s3 : BASE_SHAPE[5]! / (BASE_SHAPE[4]! + BASE_SHAPE[5]!) };
}

/** P(Y >= d) under a six-bin distribution, uniform within bins (open last bin counts fully), as on the device. */
export function probAtLeast(p: readonly number[], d: number): number {
  let total = 0;
  for (let k = 0; k < N_BINS; k++) {
    const a = BIN_EDGES[k]!;
    const b = binUpper(k);
    if (a >= d) total += p[k]!;
    else if (b > d) total += b === Infinity ? p[k]! : (p[k]! * (b - d)) / (b - a);
  }
  return Math.min(1, Math.max(0, total));
}

/**
 * Condition on a live disruption: with probability `pStay` the delay at `at` is still at least `d` (the
 * distribution truncated to [d, inf), uniform within the bin containing d), otherwise the line recovered and
 * the base distribution applies. pStay comes from the clearance survival curve, S(e + dt) / S(e).
 */
export function conditionOnLive(base: readonly number[], d: number, pStay: number): number[] {
  const trunc = new Array<number>(N_BINS).fill(0);
  for (let k = 0; k < N_BINS; k++) {
    const a = BIN_EDGES[k]!;
    const b = binUpper(k);
    if (a >= d) trunc[k] = base[k]!;
    else if (b > d) trunc[k] = b === Infinity ? base[k]! : (base[k]! * (b - d)) / (b - a);
  }
  const z = trunc.reduce((s, v) => s + v, 0);
  if (z <= 1e-12) {
    trunc.fill(0);
    trunc[binOf(d)] = 1;
  } else for (let k = 0; k < N_BINS; k++) trunc[k]! /= z;
  const w = Math.min(1, Math.max(0, pStay));
  return normalize(trunc.map((v, k) => w * v + (1 - w) * base[k]!));
}

/** Rounded probabilities that still sum to exactly 1 (largest-remainder rounding to 1e-4). */
export function roundProbabilities(p: readonly number[], digits = 4): number[] {
  const scale = 10 ** digits;
  const raw = normalize([...p]).map((v) => v * scale);
  const floor = raw.map(Math.floor);
  let left = scale - floor.reduce((a, b) => a + b, 0);
  const order = raw.map((v, i) => [v - floor[i]!, i] as const).sort((a, b) => b[0] - a[0]);
  for (const [, i] of order) {
    if (left <= 0) break;
    floor[i]!++;
    left--;
  }
  return floor.map((v) => v / scale);
}

/**
 * Edges at which coverage of an upper bound is observable on this line: a commuter "normal" only says
 * "below 15 min", a JR East Shinkansen "normal" only "below 30 min". Conformal calibration (conformal.ts) tracks
 * the 90% upper bound rounded up to this grid, the finest bound the data can confirm or refute.
 */
export function observableEdges(line: LineId): readonly number[] {
  if (!isShinkansenLine(line)) return [15, 30, 60];
  if (CENSORED_LINES.has(line)) return [30, 60];
  return [10, 15, 30, 60];
}

/** Smallest observable edge >= e (Infinity when e is beyond the last edge). */
export function roundUpToObservable(line: LineId, e: number): number {
  for (const g of observableEdges(line)) if (g >= e) return g;
  return Infinity;
}

/** Is Y < bound? 1 = covered, 0 = not covered, null = the observation cannot tell. */
export function coveredBy(iv: DelayInterval, bound: number): 0 | 1 | null {
  if (iv.hi <= bound) return 1;
  if (iv.lo >= bound) return 0;
  return null;
}
