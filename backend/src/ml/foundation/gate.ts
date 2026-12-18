import { type DelayInterval, observableEdges, probAtLeast } from "../distribution.js";
import { WindowStream } from "../empirical.js";
import { MAX_GAP_MIN } from "../labels.js";
import { MIN_MS } from "../time.js";
import type { HistoryReader } from "../types.js";
import { isLineId, isShinkansenLine, type LineId } from "../../types.js";
import { binsFromRun } from "./quantiles.js";
import type { ForecastRun, FoundationGate, LineGate, Scores } from "./types.js";

/**
 * Rolling backtest gate: per line, does the foundation forecast beat the empirical prior?
 *
 * Evidence: the hindcasts posted with the set (forecasts the job made from each of the last N days' origins,
 * with history cut at the origin; the model is zero-shot, so none of these windows was ever trained on).
 * For every hindcast step start t, the server takes the worst-delay window around t from its own history
 * (the same interval label as ml/distribution.ts) and scores both forecasters' six-bin distributions, the
 * model's built by exactly the code that serves it (`binsFromRun`). The prior is the current empirical prior,
 * which was fitted on data that includes these windows: an in-sample advantage for the prior, so the gate
 * errs towards keeping it.
 *
 * Scores (lower is better):
 *  - censored CRPS: the CRPS as the integrated Brier score over thresholds (Gneiting & Raftery 2007, JASA
 *    102:359, eq. 20), x = 1..90 min. Thresholds the interval observation does not decide (a commuter "normal" says
 *    only "below 15") are scored by their expected Brier score under the empirical prior's conditional
 *    distribution inside the interval, the same reference for both forecasters (`censoredCrps`);
 *  - Brier at 10 and 15 min, only where the threshold is one of the line's observable edges. On commuter lines
 *    every window decides 15 ("normal" = below 15, "delayed" = 15+); 10 is not observable there (null): scoring
 *    it on the few windows that decide it (delayed ones) would only reward over-forecasting.
 *
 * Rule (per line): use the model only with >= GATE_MIN_WINDOWS scored windows and >= GATE_MIN_EVENTS windows
 * of 15+ minutes, a strictly lower CRPS, and a Brier score at 15 (and at 10 when >= GATE_MIN_WINDOWS decide it)
 * no higher than the prior's. Otherwise the prior serves. Either way the result passes through ACI.
 */

export const GATE_MIN_WINDOWS = 96;
export const GATE_MIN_EVENTS = 3;
export const CRPS_MAX_MIN = 90;

/** Score of P(Y >= x) against an interval observation, or null when the interval straddles x. */
export function brierAt(p: readonly number[], iv: DelayInterval, x: number): number | null {
  const y = iv.lo >= x ? 1 : iv.hi <= x ? 0 : null;
  if (y === null) return null;
  return (probAtLeast(p, x) - y) ** 2;
}

/**
 * P_ref(Y >= x | lo <= Y < hi): the reference distribution's view of an undecided threshold (uniform within bins,
 * like the device). Falls back to the interval's midpoint position when the reference has no mass there.
 */
export function conditionalExceedance(ref: readonly number[], iv: DelayInterval, x: number): number {
  if (x <= iv.lo) return 1;
  if (x >= iv.hi) return 0;
  const a = probAtLeast(ref, iv.lo);
  const b = iv.hi === Infinity ? 0 : probAtLeast(ref, iv.hi);
  if (a - b > 1e-12) return Math.min(1, Math.max(0, (probAtLeast(ref, x) - b) / (a - b)));
  return iv.hi === Infinity ? 1 : (iv.hi - x) / (iv.hi - iv.lo);
}

/**
 * Censored CRPS (see the file comment), minutes: the sum over x = 1..maxX of the Brier score of P(Y >= x).
 * Where the observation decides x it is (P - 1{Y >= x})^2; where it does not, the expected Brier score under the
 * reference's conditional pi = P_ref(Y >= x | interval): (P - pi)^2 + pi (1 - pi). Both forecasters are scored
 * against the same reference, so the comparison stays fair; dropping undecided thresholds instead would penalise
 * a forecast of "15-30 min" on false alarms but never reward it on hits (a commuter "delayed" without minutes
 * decides nothing above 15).
 */
export function censoredCrps(p: readonly number[], iv: DelayInterval, ref: readonly number[], maxX = CRPS_MAX_MIN): number {
  let s = 0;
  for (let x = 1; x <= maxX; x++) {
    const b = brierAt(p, iv, x);
    if (b !== null) s += b;
    else {
      const pi = conditionalExceedance(ref, iv, x);
      s += (probAtLeast(p, x) - pi) ** 2 + pi * (1 - pi);
    }
  }
  return s;
}

export interface ScoreSums {
  n: number;
  crps: number;
  n10: number;
  brier10: number;
  n15: number;
  brier15: number;
  events15: number;
}
export const emptySums = (): ScoreSums => ({ n: 0, crps: 0, n10: 0, brier10: 0, n15: 0, brier15: 0, events15: 0 });

/**
 * `ref`: the reference for undecided thresholds (the empirical prior); `edges`: the line's observable edges
 * (distribution.ts). Brier at 10/15 is only scored where that threshold is observable on the line.
 */
export function addScore(s: ScoreSums, p: readonly number[], iv: DelayInterval, ref: readonly number[], edges: readonly number[] = [10, 15, 30, 60]): void {
  s.n++;
  s.crps += censoredCrps(p, iv, ref);
  const b10 = edges.includes(10) ? brierAt(p, iv, 10) : null;
  if (b10 !== null) {
    s.n10++;
    s.brier10 += b10;
  }
  const b15 = edges.includes(15) ? brierAt(p, iv, 15) : null;
  if (b15 !== null) {
    s.n15++;
    s.brier15 += b15;
    if (iv.lo >= 15) s.events15++;
  }
}

const r4 = (v: number) => Math.round(v * 1e4) / 1e4;
export function meanScores(s: ScoreSums): Scores {
  return {
    crps: s.n ? r4(s.crps / s.n) : null,
    brier10: s.n10 ? r4(s.brier10 / s.n10) : null,
    brier15: s.n15 ? r4(s.brier15 / s.n15) : null,
  };
}

/** The per-line decision from accumulated scores (same windows for both). */
export function decide(model: ScoreSums, prior: ScoreSums): LineGate {
  const m = meanScores(model);
  const p = meanScores(prior);
  const base = { n: model.n, n10: model.n10, events15: model.events15, model: m, prior: p };
  const no = (reason: string): LineGate => ({ ...base, useModel: false, reason });
  if (model.n < GATE_MIN_WINDOWS) return no(`only ${model.n} scored windows (< ${GATE_MIN_WINDOWS})`);
  if (model.events15 < GATE_MIN_EVENTS) return no(`only ${model.events15} windows of 15+ min (< ${GATE_MIN_EVENTS})`);
  // Compare unrounded means.
  const crpsM = model.crps / model.n;
  const crpsP = prior.crps / prior.n;
  if (!(crpsM < crpsP)) return no(`CRPS ${m.crps} not below the prior's ${p.crps}`);
  if (model.brier15 / model.n15 > prior.brier15 / prior.n15) return no(`Brier@15 ${m.brier15} above the prior's ${p.brier15}`);
  if (model.n10 >= GATE_MIN_WINDOWS && model.brier10 / model.n10 > prior.brier10 / prior.n10) return no(`Brier@10 ${m.brier10} above the prior's ${p.brier10}`);
  return { ...base, useModel: true, reason: `CRPS ${m.crps} < prior ${p.crps}, Brier@15 ${m.brier15} <= ${p.brier15}` };
}

export interface GateDeps {
  history: Pick<HistoryReader, "iterate">;
  /** Empirical prior distribution for (line, at): the competitor, and the shape the model's bins are split with. */
  prior: (line: LineId, at: Date) => number[];
  priorVersion: string;
  now: () => Date;
}

/**
 * Score every hindcast step of every commuter line against history (streamed; memory stays flat) and decide
 * per line. Lines that are not in any hindcast get no entry (= prior). Shinkansen lines are skipped: they are
 * served by the ordinal model.
 */
export async function evaluateGate(deps: GateDeps, hindcasts: readonly ForecastRun[], stepMinutes: number, levels: readonly number[]): Promise<FoundationGate> {
  const now = deps.now();
  const step = stepMinutes * MIN_MS;
  const needed = new Map<string, ForecastRun[]>();
  let from = Infinity;
  let to = -Infinity;
  for (const h of hindcasts) {
    const t0 = Date.parse(h.issuedAt);
    for (const [line, rows] of Object.entries(h.lines)) {
      if (!isLineId(line) || isShinkansenLine(line) || !rows?.length) continue;
      for (let k = 0; k < rows.length; k++) {
        const t = t0 + k * step;
        const key = `${line}|${t}`;
        const list = needed.get(key);
        if (list) list.push(h);
        else needed.set(key, [h]);
        from = Math.min(from, t);
        to = Math.max(to, t);
      }
    }
  }
  const sums = new Map<LineId, { model: ScoreSums; prior: ScoreSums }>();
  if (needed.size) {
    const end = Math.min(now.getTime(), to + 31 * MIN_MS);
    const stream = new WindowStream(
      from,
      end,
      (line, t, iv) => {
        if (!iv) return;
        const runs = needed.get(`${line}|${t}`);
        if (!runs) return;
        const prior = deps.prior(line, new Date(t));
        for (const run of runs) {
          const model = binsFromRun(run, stepMinutes, levels, line, t, prior);
          if (!model) continue;
          let s = sums.get(line);
          if (!s) sums.set(line, (s = { model: emptySums(), prior: emptySums() }));
          const edges = observableEdges(line);
          addScore(s.model, model, iv, prior, edges);
          addScore(s.prior, prior, iv, prior, edges);
        }
      },
      stepMinutes,
    );
    for await (const rec of deps.history.iterate({ from: new Date(from - (MAX_GAP_MIN + 10) * MIN_MS), to: new Date(end) }, { types: ["line"], batchSize: 5000 })) {
      if (rec.type === "line") stream.push(rec.row);
    }
    stream.finish(end);
  }
  const lines: FoundationGate["lines"] = {};
  const all = new Set<LineId>();
  for (const h of hindcasts) for (const l of Object.keys(h.lines)) if (isLineId(l) && !isShinkansenLine(l)) all.add(l);
  for (const line of all) {
    const s = sums.get(line) ?? { model: emptySums(), prior: emptySums() };
    lines[line] = decide(s.model, s.prior);
  }
  return { evaluatedAt: now.toISOString(), hindcasts: hindcasts.length, priorVersion: deps.priorVersion, lines };
}
