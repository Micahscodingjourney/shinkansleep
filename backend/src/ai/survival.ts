import { lineFamily } from "../ml/distribution.js";
import type { LineId } from "../types.js";
import type { CauseCategory } from "./cause.js";
import { type Incident, incidentDurationMin } from "./incidents.js";

/** Kaplan-Meier estimator: S(t) at each distinct event time (censored observations reduce the risk set only). */
export function kaplanMeier(durationsMin: number[], censored: boolean[]): { t: number[]; s: number[] } {
  const idx = durationsMin.map((d, i) => i).sort((a, b) => durationsMin[a]! - durationsMin[b]!);
  let atRisk = durationsMin.length;
  let s = 1;
  const t: number[] = [];
  const out: number[] = [];
  for (let i = 0; i < idx.length; ) {
    const d = durationsMin[idx[i]!]!;
    let events = 0;
    let removed = 0;
    while (i < idx.length && durationsMin[idx[i]!] === d) {
      if (!censored[idx[i]!]) events++;
      removed++;
      i++;
    }
    if (events > 0) {
      s *= 1 - events / atRisk;
      t.push(d);
      out.push(s);
    }
    atRisk -= removed;
  }
  return { t, s: out };
}

/** Smallest t with S(t) <= level, or null when the curve never gets there (heavy censoring). */
export function kmQuantile(km: { t: number[]; s: number[] }, level: number): number | null {
  for (let i = 0; i < km.t.length; i++) if (km.s[i]! <= level + 1e-12) return km.t[i]!;
  return null;
}

export interface ClearanceStats {
  n: number;
  medianMin: number | null;
  p25Min: number | null;
  p75Min: number | null;
  source: "line+cause" | "cause" | "all";
}

export const MIN_CLEARANCE_N = 10;

/** Typical clearance time (KM quantiles), backing off from line+cause to cause to all when n < 10. */
export function clearanceStats(incidents: readonly Incident[], q: { line: LineId; cause: CauseCategory }): ClearanceStats {
  const pools: [ClearanceStats["source"], (i: Incident) => boolean][] = [
    ["line+cause", (i) => i.line === q.line && i.cause === q.cause],
    ["cause", (i) => i.cause === q.cause],
    ["all", () => true],
  ];
  let chosen: { src: ClearanceStats["source"]; list: Incident[] } = { src: "all", list: [...incidents] };
  for (const [src, f] of pools) {
    const list = incidents.filter(f);
    if (list.length >= MIN_CLEARANCE_N) {
      chosen = { src, list };
      break;
    }
  }
  const km = kaplanMeier(chosen.list.map(incidentDurationMin), chosen.list.map((i) => i.censored));
  const r = (v: number | null) => (v === null ? null : Math.round(v));
  return { n: chosen.list.length, medianMin: r(kmQuantile(km, 0.5)), p25Min: r(kmQuantile(km, 0.75)), p75Min: r(kmQuantile(km, 0.25)), source: chosen.src };
}

/* ------------------------------------------------------------------------------------------------ *
 * Clearance interval with a coverage guarantee (docs/WAVE1.md section 4 D).                          *
 * ------------------------------------------------------------------------------------------------ */

/** S(t) of a Kaplan-Meier curve (right-continuous step function; 1 before the first event). */
export function kmSurvival(km: { t: number[]; s: number[] }, t: number): number {
  let s = 1;
  for (let i = 0; i < km.t.length && km.t[i]! <= t; i++) s = km.s[i]!;
  return s;
}

export type HourBand = "night" | "morning" | "midday" | "evening" | "late";
/** JST hour bands of the incident start: 0-6, 6-10 (morning rush), 10-16, 16-20 (evening rush), 20-24. */
export function hourBand(t: number): HourBand {
  const h = new Date(t + 9 * 3_600_000).getUTCHours();
  if (h < 6) return "night";
  if (h < 10) return "morning";
  if (h < 16) return "midday";
  if (h < 20) return "evening";
  return "late";
}

export interface ClearanceInterval {
  /** Earliest / latest expected return to normal service (ISO), from now. highAt null: no finite bound. */
  lowAt: string;
  highAt: string | null;
  /** Minutes from now. */
  lowMin: number;
  highMin: number | null;
  /** Promised coverage of [lowAt, highAt] for the time service returns to normal. */
  coverage: 0.9;
  method: "conformal" | "km";
  /** Past incidents behind the interval (calibration set for conformal, the KM pool for km). */
  n: number;
  /** Conditioning cell actually used. */
  cell: "cause+family+hour" | "cause+family" | "family" | "all";
}

export const CLEARANCE_ALPHA = 0.1;
/** Calibration incidents needed for a finite split-conformal quantile at level 1 - alpha/2 = 0.95 (n >= 19). */
export const MIN_CONFORMAL_N = 20;
/** Incidents needed for the KM fallback. */
export const MIN_KM_INTERVAL_N = 5;

/** Deterministic split: about half of the incidents fit the point predictor, the rest calibrate. */
const inTrainHalf = (id: string) => {
  let h = 2166136261;
  for (let i = 0; i < id.length; i++) h = Math.imul(h ^ id.charCodeAt(i), 16777619);
  return ((h >>> 0) & 1) === 0;
};

/** k-th smallest (1-based) of xs; Infinity when k > n (the conformal convention). */
function orderStat(xs: number[], k: number): number {
  if (k > xs.length) return Infinity;
  return [...xs].sort((a, b) => a - b)[Math.max(0, k - 1)]!;
}

/**
 * Smallest s with KM-estimated P(S <= s) >= level for right-censored scores (null when the curve never
 * gets there). Without censoring this is the ceil(level * n)-th order statistic.
 */
function kmScoreQuantile(scores: number[], censored: boolean[], level: number): number | null {
  if (level > 1) return null;
  const km = kaplanMeier(scores.map((s) => s), censored);
  for (let i = 0; i < km.t.length; i++) if (1 - km.s[i]! >= level - 1e-12) return km.t[i]!;
  return null;
}

/**
 * Two-sided conformalized clearance interval for an ongoing incident that started at `startedAt` and has
 * lasted e = now - startedAt minutes. Target: P(L <= T <= U | T > e) >= 1 - alpha with alpha = 0.1, for the
 * total duration T. Each side gets alpha/2 (Bonferroni), and scores are on the log scale relative to a point
 * prediction m (the conditional Kaplan-Meier median of a disjoint training half), so the interval scales with
 * typical durations.
 *
 * Conditioning: cause x line family x JST hour band of the start, backing off to cause x family, then family,
 * whenever fewer than MIN_CONFORMAL_N calibration incidents remain; only past incidents that lasted beyond e
 * are used (conditioning on survival to e, as in conformal prediction on a subpopulation).
 *
 *  - Lower bound (finite-sample valid): split conformal on s = log m - log T~ with T~ = min(T, C), the
 *    observed duration. Since T~ <= T, P(T >= L) >= P(T~_new >= L) >= 1 - alpha/2: the "use the censored
 *    time" lower prediction bound of Candès, Lei & Ren (2023), "Conformalized survival analysis", JRSS-B
 *    85(1):24-45, which is conservative but needs no censoring model.
 *  - Upper bound: scores s = log T - log m are right-censored when the incident's end was not observed. We
 *    take the (1 - alpha/2)(1 + 1/n) quantile of their Kaplan-Meier distribution, i.e. inverse-probability-
 *    of-censoring weighting (Robins & Rotnitzky 1992) of the conformal scores, as in weighted conformal
 *    prediction (Tibshirani, Barber, Candès & Ramdas 2019, NeurIPS) and the IPCW approach of Candès-Lei-Ren.
 *    Without censoring it is exactly split conformal; with independent censoring it is asymptotically valid.
 *    If the KM curve never reaches the level (heavy censoring) there is no finite conformal upper bound and
 *    we fall back to KM.
 * Fallback ("km", small n): quantiles 0.05 and 0.95 of the Kaplan-Meier curve of durations among incidents
 * that lasted beyond e, i.e. of S(t) / S(e); highMin is null when that curve does not reach 0.05.
 */
export function clearanceInterval(
  incidents: readonly Incident[],
  q: { line: LineId; cause: CauseCategory; startedAt: Date; now: Date },
  opts: { alpha?: number; minConformalN?: number } = {},
): ClearanceInterval | null {
  const alpha = opts.alpha ?? CLEARANCE_ALPHA;
  const minN = opts.minConformalN ?? MIN_CONFORMAL_N;
  const now = q.now.getTime();
  const start = q.startedAt.getTime();
  const e = Math.max(0, (now - start) / 60_000);
  const fam = lineFamily(q.line);
  const band = hourBand(start);
  // Past incidents only (never the current one), that lasted beyond e.
  const past = incidents.filter((i) => Date.parse(i.start) < start && incidentDurationMin(i) > e);
  const cells: [ClearanceInterval["cell"], (i: Incident) => boolean][] = [
    ["cause+family+hour", (i) => i.cause === q.cause && lineFamily(i.line) === fam && hourBand(Date.parse(i.start)) === band],
    ["cause+family", (i) => i.cause === q.cause && lineFamily(i.line) === fam],
    ["family", (i) => lineFamily(i.line) === fam],
  ];
  const at = (min: number) => new Date(now + min * 60_000).toISOString();
  const finish = (lowTotal: number, highTotal: number | null, method: ClearanceInterval["method"], n: number, cell: ClearanceInterval["cell"]): ClearanceInterval => {
    const lowMin = Math.max(0, Math.floor(lowTotal - e));
    const highMin = highTotal === null || !Number.isFinite(highTotal) ? null : Math.max(lowMin, Math.ceil(highTotal - e));
    return { lowAt: at(lowMin), highAt: highMin === null ? null : at(highMin), lowMin, highMin, coverage: 0.9, method, n, cell };
  };

  for (const [cell, f] of cells) {
    const pool = past.filter(f);
    const train = pool.filter((i) => inTrainHalf(i.id));
    const cal = pool.filter((i) => !inTrainHalf(i.id));
    if (cal.length < minN || train.length < MIN_KM_INTERVAL_N) continue;
    const m = kmQuantile(kaplanMeier(train.map(incidentDurationMin), train.map((i) => i.censored)), 0.5);
    if (m === null || !(m > 0)) continue;
    const logM = Math.log(m);
    const obs = cal.map((i) => Math.max(1e-6, incidentDurationMin(i)));
    const n = cal.length;
    const qLo = orderStat(obs.map((t) => logM - Math.log(t)), Math.ceil((1 - alpha / 2) * (n + 1)));
    const qHi = kmScoreQuantile(obs.map((t) => Math.log(t) - logM), cal.map((i) => i.censored), (1 - alpha / 2) * (1 + 1 / n));
    if (qHi === null || !Number.isFinite(qLo)) continue;
    return finish(Math.max(e, m * Math.exp(-qLo)), m * Math.exp(qHi), "conformal", n, cell);
  }

  // KM fallback over the first cell with enough incidents (or all past incidents).
  let chosen: { cell: ClearanceInterval["cell"]; pool: Incident[] } | null = null;
  for (const [cell, f] of cells) {
    const pool = past.filter(f);
    if (pool.length >= MIN_KM_INTERVAL_N) {
      chosen = { cell, pool };
      break;
    }
  }
  if (!chosen && past.length) chosen = { cell: "all", pool: past };
  if (!chosen) return null;
  const km = kaplanMeier(chosen.pool.map(incidentDurationMin), chosen.pool.map((i) => i.censored));
  const lo = kmQuantile(km, 1 - alpha / 2);
  const hi = kmQuantile(km, alpha / 2);
  return finish(lo ?? e, hi, "km", chosen.pool.length, chosen.cell);
}

/**
 * P(a disruption on `line` that has lasted elapsedMin is still on after deltaMin more): S(e + dt) / S(e) from
 * the Kaplan-Meier curve of the line family's incidents (null with fewer than 10 incidents beyond e).
 */
export function persistenceProbability(incidents: readonly Incident[], line: LineId, elapsedMin: number, deltaMin: number): number | null {
  const fam = lineFamily(line);
  const pool = incidents.filter((i) => lineFamily(i.line) === fam && incidentDurationMin(i) > elapsedMin);
  if (pool.length < MIN_CLEARANCE_N) return null;
  const km = kaplanMeier(pool.map(incidentDurationMin), pool.map((i) => i.censored));
  // Conditional on T > e already (pool), so S(e) = 1 here.
  return kmSurvival(km, elapsedMin + Math.max(0, deltaMin));
}
