import { applyPlatt, fitPlatt, type PlattParams } from "../ml/calibration.js";
import { choleskySolve, sigmoid } from "../ml/linalg.js";
import type { LineThresholds } from "./thresholds.js";

/**
 * Suspension risk: P(the line is suspended or delayed 30+ min at some point in the 12 h from `at`), a
 * logistic model over threshold-scaled weather forecasts, JMA warnings and recent strong quakes.
 *
 *   logit p = w0 + w1 wind + w2 rain + w3 snow + w4 warning + w5 quake + w6 exposure*wind
 *
 *   wind    = h(max gust / line's wind stop speed)       h(r) = clamp((r - 0.5) / 0.5, 0, 2):
 *   rain    = h(max hourly rain / line's rain stop rate)  0 at half the threshold, 1 at it, 2 at 1.5x
 *   snow    = h(max hourly snowfall / trouble rate)
 *   warning = highest active JMA level on the line's prefectures (0 none, 1 advisory, 2 warning, 3 emergency)
 *   quake   = 1 after a shindo 4+ quake on the line's prefectures within 2 h
 *   exposure*wind: the wind term again, weighted by how exposed the line is (bridges, bay shore)
 *
 * The hinge keeps calm weather at exactly zero (no drift of the baseline with everyday breezes) and caps
 * extreme forecasts. Coefficients: PRIOR_W below until a fit on our history beats it out of sample
 * (risk/fit.ts); then Platt scaling; then the ACI recalibration in risk/service.ts.
 */
export const FEATURE_NAMES = ["intercept", "wind", "rain", "snow", "warning", "quake", "exposedWind"] as const;
export type FeatureName = (typeof FEATURE_NAMES)[number];
export const N_FEATURES = FEATURE_NAMES.length;

/**
 * Documented prior (owner may tune; the fit replaces it when history allows):
 *  - intercept -3.2: about 4% of 12 h windows see a 30+ min disruption from any cause in calm weather
 *    (Tokyo-area lines lose 30+ min to incidents a few times a month).
 *  - wind 1.0 + exposedWind 3.5: gusts at the stop speed on a fully exposed line (Keiyo) give
 *    logit -3.2 + 1 + 3.5 = 1.3, p 0.79; on a sheltered or underground line the same gusts add little.
 *  - rain 2.5: rain at the stop rate alone gives p 0.33, at 1.5x the rate 0.86.
 *  - snow 2.0: snowfall at the trouble rate gives p 0.23, twice the rate 0.69.
 *  - warning 0.8 per level: an advisory multiplies the odds by 2.2, a warning by 5.
 *  - quake 4.0: after shindo 4+ most operators stop for inspection; p about 0.69 from calm.
 */
export const PRIOR_W: readonly number[] = [-3.2, 1.0, 2.5, 2.0, 0.8, 4.0, 3.5];
/** Prior standard deviations for the MAP fit (the intercept may move more). */
export const PRIOR_SD: readonly number[] = [2, 1, 1, 1, 1, 1, 1];
export const PRIOR_VERSION = "risk-prior-v1";

export const LEVEL_MEDIUM = 0.2;
export const LEVEL_HIGH = 0.5;
export type RiskLevel = "low" | "medium" | "high";
export function riskLevel(p: number): RiskLevel {
  return p >= LEVEL_HIGH ? "high" : p >= LEVEL_MEDIUM ? "medium" : "low";
}

export const hinge = (r: number) => Math.min(2, Math.max(0, (r - 0.5) / 0.5));

export interface RiskInputs {
  gustMs: number | null;
  rainMmH: number | null;
  snowCmH: number | null;
  /** 0..3 */
  warningLevel: number;
  quake: boolean;
}

export function features(x: RiskInputs, t: Pick<LineThresholds, "windStopMs" | "rainStopMmH" | "snowTroubleCmH" | "exposure">): number[] {
  const wind = x.gustMs === null ? 0 : hinge(x.gustMs / t.windStopMs);
  const rain = x.rainMmH === null ? 0 : hinge(x.rainMmH / t.rainStopMmH);
  const snow = x.snowCmH === null ? 0 : hinge(x.snowCmH / t.snowTroubleCmH);
  const warning = Math.min(3, Math.max(0, Math.round(x.warningLevel)));
  return [1, wind, rain, snow, warning, x.quake ? 1 : 0, t.exposure * wind];
}

export const dot = (w: readonly number[], x: readonly number[]) => w.reduce((s, wi, i) => s + wi * (x[i] ?? 0), 0);

/** A serializable model: coefficients + Platt calibration of their score. */
export interface RiskModel {
  version: string;
  source: "model" | "prior";
  w: number[];
  platt: PlattParams | null;
  trainedThrough: string | null;
  /** When the last fit ran (also when it kept the prior); null for the built-in prior. */
  fittedAt: string | null;
  /** Fit diagnostics (null for the plain prior). */
  fit: FitReport | null;
}

export interface FitReport {
  nTrain: number;
  nCalib: number;
  nTest: number;
  positives: number;
  /** Test-fold log loss and Brier of the shipped candidate and of the plain prior. */
  testLogLoss: number;
  testBrier: number;
  priorLogLoss: number;
  priorBrier: number;
  chosen: "fitted" | "prior+platt" | "prior";
  reasons: string[];
}

export const PRIOR_MODEL: RiskModel = { version: PRIOR_VERSION, source: "prior", w: [...PRIOR_W], platt: null, trainedThrough: null, fittedAt: null, fit: null };

/** Calibrated probability (before ACI). */
export function predict(m: RiskModel, x: readonly number[]): number {
  const s = dot(m.w, x);
  return m.platt ? applyPlatt(m.platt, s) : sigmoid(s);
}

/**
 * MAP logistic regression with a Gaussian prior N(PRIOR_W, PRIOR_SD^2) by Newton's method. A column that is
 * always 0 in the data (warnings and quakes are not in our history) keeps its prior coefficient exactly:
 * the data only move what they can inform.
 */
export function fitMap(X: readonly number[][], y: readonly number[], prior: readonly number[] = PRIOR_W, sd: readonly number[] = PRIOR_SD): number[] {
  const n = prior.length;
  const w = [...prior];
  for (let it = 0; it < 50; it++) {
    const H = new Float64Array(n * n);
    const g = new Float64Array(n);
    for (let j = 0; j < n; j++) {
      const prec = 1 / (sd[j]! * sd[j]!);
      g[j] = prec * (w[j]! - prior[j]!);
      H[j * n + j] = prec;
    }
    for (let i = 0; i < X.length; i++) {
      const x = X[i]!;
      const p = sigmoid(dot(w, x));
      const d = p - y[i]!;
      const v = p * (1 - p);
      for (let a = 0; a < n; a++) {
        const xa = x[a]!;
        if (xa === 0) continue;
        g[a] = g[a]! + d * xa;
        for (let b = 0; b < n; b++) H[a * n + b] = H[a * n + b]! + v * xa * x[b]!;
      }
    }
    const step = choleskySolve(H, g, n);
    if (!step) break;
    let size = 0;
    for (let j = 0; j < n; j++) {
      w[j] = w[j]! - step[j]!;
      size += Math.abs(step[j]!);
    }
    if (size < 1e-9) break;
  }
  return w;
}

export function logLoss(p: readonly number[], y: readonly number[]): number {
  let s = 0;
  for (let i = 0; i < p.length; i++) {
    const q = Math.min(1 - 1e-9, Math.max(1e-9, p[i]!));
    s -= y[i] ? Math.log(q) : Math.log(1 - q);
  }
  return p.length ? s / p.length : 0;
}

export function brier(p: readonly number[], y: readonly number[]): number {
  let s = 0;
  for (let i = 0; i < p.length; i++) s += (p[i]! - y[i]!) ** 2;
  return p.length ? s / p.length : 0;
}

export interface TrainingWindow {
  /** Window start (ms). */
  t: number;
  x: number[];
  y: 0 | 1;
}

/** Minimum events before a fit may replace the prior. */
export const MIN_TRAIN_POSITIVES = 20;
export const MIN_TEST_POSITIVES = 5;

/**
 * Time-ordered split 60 / 20 / 20: fit on the oldest 60%, Platt on the next 20%, judge on the newest 20%.
 * Candidates: plain prior, prior + Platt, fitted + Platt. A candidate other than the prior ships only when
 * its test log loss beats the prior's; the shipped one is then refitted on train+calib.
 */
export function fitRiskModel(rows: TrainingWindow[], now: Date): RiskModel {
  const sorted = [...rows].sort((a, b) => a.t - b.t);
  const n = sorted.length;
  const a = Math.floor(n * 0.6);
  const b = Math.floor(n * 0.8);
  const train = sorted.slice(0, a);
  const calib = sorted.slice(a, b);
  const test = sorted.slice(b);
  const pos = (r: TrainingWindow[]) => r.reduce((s, x) => s + x.y, 0);
  const reasons: string[] = [];
  const positives = pos(sorted);
  const ys = (r: TrainingWindow[]) => r.map((x) => x.y);
  const priorP = test.map((r) => sigmoid(dot(PRIOR_W, r.x)));
  const base: FitReport = {
    nTrain: train.length, nCalib: calib.length, nTest: test.length, positives,
    testLogLoss: logLoss(priorP, ys(test)), testBrier: brier(priorP, ys(test)),
    priorLogLoss: logLoss(priorP, ys(test)), priorBrier: brier(priorP, ys(test)),
    chosen: "prior", reasons,
  };
  if (pos(train) < MIN_TRAIN_POSITIVES || pos(test) < MIN_TEST_POSITIVES || pos(calib) < 1) {
    reasons.push(`not enough events (train ${pos(train)} / calib ${pos(calib)} / test ${pos(test)}; need ${MIN_TRAIN_POSITIVES} / 1 / ${MIN_TEST_POSITIVES})`);
    return { ...PRIOR_MODEL, fittedAt: now.toISOString(), fit: base };
  }
  const plattOn = (w: number[], r: TrainingWindow[]) =>
    fitPlatt(Float64Array.from(r.map((x) => dot(w, x.x))), Uint8Array.from(r.map((x) => x.y)));
  const wFit = fitMap(train.map((r) => r.x), ys(train));
  const cands = [
    { chosen: "prior+platt" as const, w: [...PRIOR_W], platt: plattOn([...PRIOR_W], calib) },
    { chosen: "fitted" as const, w: wFit, platt: plattOn(wFit, calib) },
  ].map((c) => {
    const p = test.map((r) => applyPlatt(c.platt, dot(c.w, r.x)));
    return { ...c, ll: logLoss(p, ys(test)), br: brier(p, ys(test)) };
  });
  const best = cands.reduce((x, y) => (y.ll < x.ll ? y : x));
  if (!(best.ll < base.priorLogLoss)) {
    reasons.push(`no candidate beats the prior on the test fold (best ${best.chosen} ${best.ll.toFixed(4)} vs ${base.priorLogLoss.toFixed(4)})`);
    return { ...PRIOR_MODEL, fittedAt: now.toISOString(), fit: base };
  }
  reasons.push(`${best.chosen} beats the prior on the test fold (${best.ll.toFixed(4)} < ${base.priorLogLoss.toFixed(4)})`);
  // Refit on everything but the test fold's calibration role: coefficients on train+calib, Platt on test+calib.
  const older = sorted.slice(0, b);
  const recent = sorted.slice(a);
  const w = best.chosen === "fitted" ? fitMap(older.map((r) => r.x), ys(older)) : [...PRIOR_W];
  const platt = plattOn(w, recent);
  const date = now.toISOString().slice(0, 10);
  return {
    version: best.chosen === "fitted" ? `risk-logit-${date}` : `${PRIOR_VERSION}+platt-${date}`,
    source: best.chosen === "fitted" ? "model" : "prior",
    w,
    platt,
    trainedThrough: sorted.length ? new Date(sorted[n - 1]!.t).toISOString() : null,
    fittedAt: now.toISOString(),
    fit: { ...base, testLogLoss: best.ll, testBrier: best.br, chosen: best.chosen },
  };
}

