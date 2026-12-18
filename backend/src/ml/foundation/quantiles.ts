import { BASE_SHAPE, BIN_EDGES, binUpper, N_BINS, observableEdges, probAtLeast } from "../distribution.js";
import { LABEL_WINDOW_BEFORE_MIN, LABEL_WINDOW_MIN } from "../labels.js";
import { MIN_MS } from "../time.js";
import type { LineId } from "../../types.js";
import type { ForecastRun } from "./types.js";

/**
 * From quantile forecasts to the six-bin delay distribution (pure).
 *
 * A row of quantiles q_1 <= ... <= q_K at levels tau_1 < ... < tau_K defines a piecewise-linear CDF through
 * (q_i, tau_i), with F(0-) = 0 (delays are >= 0). Exceedance P(L >= x) = 1 - F(x-):
 *  - x <= 0: 1;
 *  - 0 < x <= q_1: 1 - tau_1 x / q_1 (linear from the origin);
 *  - q_i < x <= q_{i+1}: linear interpolation between the knots;
 *  - x > q_K: the model only says "at most 1 - tau_K". There we take the empirical prior's own tail, capped at
 *    1 - tau_K: min(1 - tau_K, P_emp(Y >= x)). With all quantiles at 0 (the usual quiet commuter hour) the
 *    tail is the prior's (capped at 10%), and the model departs from the prior only where it sees something.
 */
export function exceedance(levels: readonly number[], q: readonly number[], x: number, tail: (x: number) => number): number {
  if (x <= 0) return 1;
  const K = levels.length;
  let i = -1;
  for (let j = 0; j < K; j++) if (q[j]! < x) i = j;
  let p: number;
  if (i < 0) p = 1 - (levels[0]! * x) / q[0]!;
  else if (i === K - 1) p = Math.min(1 - levels[K - 1]!, tail(x));
  else {
    const a = q[i]!;
    const b = q[i + 1]!;
    p = 1 - (levels[i]! + ((levels[i + 1]! - levels[i]!) * (x - a)) / (b - a));
  }
  return Math.min(1, Math.max(0, p));
}

/** Step indices of a run whose [start, end) overlaps the label window [at - 5 min, at + 30 min). */
export function stepsForWindow(run: Pick<ForecastRun, "issuedAt">, stepMinutes: number, steps: number, at: number): number[] {
  const t0 = Date.parse(run.issuedAt);
  const step = stepMinutes * MIN_MS;
  const a = at - LABEL_WINDOW_BEFORE_MIN * MIN_MS;
  const b = at + LABEL_WINDOW_MIN * MIN_MS;
  const out: number[] = [];
  for (let k = Math.max(0, Math.floor((a - t0) / step)); k < steps; k++) {
    const s = t0 + k * step;
    if (s >= b) break;
    if (s + step > a) out.push(k);
  }
  return out;
}

/** Does the run cover the whole window around `at` for this line? */
export function runCovers(run: ForecastRun, stepMinutes: number, line: LineId, at: number): boolean {
  const rows = run.lines[line];
  if (!rows?.length) return false;
  const t0 = Date.parse(run.issuedAt);
  return at >= t0 && at + LABEL_WINDOW_MIN * MIN_MS <= t0 + rows.length * stepMinutes * MIN_MS;
}

/**
 * Six-bin distribution of the worst delay around `at` from a run (null when the run does not cover `at`).
 * Exceedances are taken at the line's observable edges (commuter: 15, 30, 60), as the maximum over the steps
 * the window overlaps (the worst delay in the window is at least each step's). The mass below the first
 * edge and between edges is split with the empirical prior's shape inside that range: the series cannot
 * tell 3 from 12 minutes on a commuter line, so neither may the model.
 */
export function binsFromRun(run: ForecastRun, stepMinutes: number, levels: readonly number[], line: LineId, at: number, empirical: readonly number[]): number[] | null {
  if (!runCovers(run, stepMinutes, line, at)) return null;
  const rows = run.lines[line]!;
  const ks = stepsForWindow(run, stepMinutes, rows.length, at);
  if (!ks.length) return null;
  const emp = empirical.length === N_BINS ? empirical : BASE_SHAPE;
  const tail = (x: number) => probAtLeast(emp, x);
  const edges = observableEdges(line).filter((e) => e > 0);
  // Exceedance at each edge, maxed over steps, then forced non-increasing.
  const ex: number[] = edges.map((e) => Math.max(...ks.map((k) => exceedance(levels, rows[k]!, e, tail))));
  for (let j = 1; j < ex.length; j++) ex[j] = Math.min(ex[j]!, ex[j - 1]!);
  // Ranges [0, e1), [e1, e2), ..., [eK, inf) with their probabilities; split each over its bins by the prior.
  const bounds = [0, ...edges, Infinity];
  const mass = [1 - ex[0]!, ...ex.map((v, j) => v - (j + 1 < ex.length ? ex[j + 1]! : 0))];
  const out = new Array<number>(N_BINS).fill(0);
  for (let r = 0; r < mass.length; r++) {
    const ks2 = [...Array(N_BINS).keys()].filter((k) => BIN_EDGES[k]! >= bounds[r]! && binUpper(k) <= bounds[r + 1]!);
    if (!ks2.length) continue;
    const z = ks2.reduce((s, k) => s + emp[k]!, 0);
    const zb = ks2.reduce((s, k) => s + BASE_SHAPE[k]!, 0);
    for (const k of ks2) out[k] = Math.max(0, mass[r]!) * (z > 0 ? emp[k]! / z : BASE_SHAPE[k]! / zb);
  }
  const s = out.reduce((a, b) => a + b, 0);
  return s > 0 ? out.map((v) => v / s) : [...emp];
}

/** "foundation-<model>-<YYYY-MM-DD of the issue time, UTC>". */
export function foundationModelVersion(model: string, issuedAt: string): string {
  return `foundation-${model}-${issuedAt.slice(0, 10)}`;
}
