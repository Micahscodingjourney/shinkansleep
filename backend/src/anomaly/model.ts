import { choleskySolve, sigmoid } from "../ml/linalg.js";
import type { DirectionFeatures } from "./detector.js";

/**
 * Logistic combiner for P(disruption) (docs/WAVE2.md section 2, J):
 *
 *   z_sensor = b0 + b1 · stall + b2 · nStalled + b3 · gap
 *   P        = σ(z_sensor + crowdLogOdds)
 *
 * The sensor part is a ridge logistic regression fitted on synthetic snapshot sequences (`backtest.ts`) with
 * case weights that set the disruption base rate to BASE_RATE, so P is calibrated for a realistic prevalence
 * rather than the simulator's (prior correction, King & Zeng 2001). Crowd reports enter as independent evidence:
 * their reliability-weighted, clamped log-odds (`ai/crowd.ts`, ±2.5) add to the logit with weight 1, the same
 * pooling rule the crowd fusion already uses. k (the MAD multiplier of the stall threshold) is chosen on the
 * same backtest. Re-fit with `npx tsx eval/anomaly.ts`; `npm run eval` gates the committed values.
 */
export const BASE_RATE = 0.01;
export const EMIT_P = 0.7;

export interface AnomalyModel {
  version: string;
  k: number;
  intercept: number;
  stall: number;
  nStalled: number;
  gap: number;
}

/**
 * Fitted by `npx tsx eval/anomaly.ts` (seeds 1-160 train, 161-240 validation; k grid 2-5 tied on the objective
 * for k <= 3, ties go to the smaller k, i.e. earlier detection). nStalled came out negative (it is collinear
 * with the stall ratio once followers queue) and was dropped, so P stays monotone in the evidence.
 */
export const ANOMALY_MODEL: AnomalyModel = {
  version: "anomaly-v1",
  k: 2,
  intercept: -8.5,
  stall: 1.156,
  nStalled: 0,
  gap: 6.089,
};

export const FEATURE_NAMES = ["stall", "nStalled", "gap"] as const;

export function featureVector(f: Pick<DirectionFeatures, "stall" | "nStalled" | "gap">): [number, number, number] {
  return [f.stall, f.nStalled, f.gap];
}

export function sensorLogit(f: Pick<DirectionFeatures, "stall" | "nStalled" | "gap">, m: AnomalyModel = ANOMALY_MODEL): number {
  return m.intercept + m.stall * f.stall + m.nStalled * f.nStalled + m.gap * f.gap;
}

/**
 * "stalled" when a train has stood still for at least 1.5x its segment threshold (log 1.5 ≈ 0.405): a gap
 * downstream of a stalled train is explained by the stall. Otherwise "gap".
 */
export const STALL_KIND_MIN = Math.log(1.5);
export function signalKind(f: Pick<DirectionFeatures, "stall">): "stalled" | "gap" {
  return f.stall >= STALL_KIND_MIN ? "stalled" : "gap";
}

/** P(disruption) from the sensor logit and the crowd's clamped log-odds. */
export function fuseProbability(zSensor: number, crowdLogOdds: number): number {
  return sigmoid(zSensor + (Number.isFinite(crowdLogOdds) ? crowdLogOdds : 0));
}

/**
 * Weighted ridge logistic regression by Newton-Raphson. `x` rows exclude the intercept (added here, not
 * penalized). Returns [intercept, ...coefficients].
 */
export function fitLogistic(x: number[][], y: number[], w: number[], lambda = 1, iterations = 50): number[] {
  const d = (x[0]?.length ?? 0) + 1;
  let beta = new Array<number>(d).fill(0);
  for (let it = 0; it < iterations; it++) {
    const H = new Float64Array(d * d);
    const g = new Float64Array(d);
    for (let i = 0; i < x.length; i++) {
      const row = [1, ...x[i]!];
      let z = 0;
      for (let j = 0; j < d; j++) z += beta[j]! * row[j]!;
      const p = sigmoid(z);
      const wi = w[i]!;
      for (let j = 0; j < d; j++) {
        g[j]! += wi * (y[i]! - p) * row[j]!;
        for (let k = 0; k <= j; k++) H[j * d + k]! += wi * p * (1 - p) * row[j]! * row[k]!;
      }
    }
    for (let j = 1; j < d; j++) {
      g[j]! -= lambda * beta[j]!;
      H[j * d + j]! += lambda;
    }
    for (let j = 0; j < d; j++) for (let k = j + 1; k < d; k++) H[j * d + k] = H[k * d + j]!;
    const step = choleskySolve(H, g, d);
    if (!step) break;
    beta = beta.map((b, j) => b + step[j]!);
    let norm = 0;
    for (let j = 0; j < d; j++) norm += step[j]! * step[j]!;
    if (norm < 1e-12) break;
  }
  return beta;
}
