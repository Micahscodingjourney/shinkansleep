import { cdf, N_BINS } from "./distribution.js";

/**
 * Adaptive Conformal Inference for the upper tail of the delay distribution.
 *
 * Method: Gibbs & Candès (2021), "Adaptive Conformal Inference Under Distribution Shift", NeurIPS 34.
 * We want P(Y < q_t) >= 1 - alpha with alpha = 0.1, where q_t is the upper 90% bound of the served
 * distribution for line family f. Delays are not exchangeable (weather, seasons, timetable changes), so
 * instead of a fixed quantile level ACI keeps an adaptive level alpha_t and updates it online after each
 * observation:
 *
 *     err_t     = 1{ Y_t >= q_t(1 - alpha_t) }          (q_t(1 - alpha_t): the base forecast's quantile)
 *     alpha_t+1 = alpha_t + gamma (alpha - err_t)
 *
 * Misses lower alpha_t (a higher quantile, wider tail), hits raise it. Whatever the data do, the long-run
 * miss rate satisfies |(1/T) sum err_t - alpha| <= (max(alpha_1, 1 - alpha_1) + gamma) / (gamma T)
 * (Gibbs & Candès 2021, Proposition 4.1): coverage is guaranteed on average over time, without assumptions
 * on the distribution of the data. gamma = 0.005 as in the paper's experiments.
 *
 * Fail-safe variant (ours): alpha_t is projected onto (-inf, ALPHA_MAX]. Delays are discrete and most
 * sources only reveal "below 10/15/30 min", so the smallest observable bound often covers far more than 90%;
 * plain ACI would then push alpha_t past 1 and start predicting empty sets to bring coverage *down* to 90%.
 * With the projection, alpha_{T+1} = alpha_1 + gamma sum(alpha - err_t) - P with P >= 0 (mass removed by the
 * projection) and alpha_{T+1} >= -gamma, so (1/T) sum err_t <= alpha + (alpha_1 + gamma) / (gamma T): the
 * guarantee becomes one-sided, coverage >= 90% minus a vanishing term, and over-coverage is allowed. That is
 * the direction that matters for an alarm app (a too-narrow tail is the unsafe error).
 *
 * Serving: rather than reporting a separate bound, the served six-bin distribution is recalibrated so that
 * *its own* 90% quantile is the base forecast's (1 - alpha_t) quantile. We use the monotone CDF map
 * F'(x) = F(x)^lambda with lambda = ln(1 - alpha) / ln(1 - alpha_t), so F'(x) >= 0.9 iff F(x) >= 1 - alpha_t.
 * This is a quantile recalibration in the sense of Kuleshov, Fenner & Ermon (2018, ICML) with a one-parameter
 * map: it keeps the order of the bins, sums to 1, and lambda > 1 (alpha_t < alpha) fattens the tail while
 * lambda < 1 thins it.
 */

export const ACI_TARGET_ALPHA = 0.1;
export const ACI_GAMMA = 0.005;
/** alpha_t may leave [0, 1] (ACI allows it); for serving it is clamped to this range. */
export const ACI_ALPHA_CLAMP: [number, number] = [0.002, 0.5];
/** Rolling window for the reported recent coverage. */
export const ACI_ROLLING = 500;
/** Upper projection of alpha_t (see the file comment); equals the serving clamp. */
export const ACI_ALPHA_MAX = 0.5;

export interface AciState {
  alpha: number;
  alphaT: number;
  gamma: number;
  /** Observations used (determinable ones). */
  n: number;
  /** Misses among them (long-run coverage = 1 - misses / n). */
  misses: number;
  /** Last ACI_ROLLING errors as a "0"/"1" string, oldest first (compact for the KV store). */
  recent: string;
}

export function newAciState(alpha = ACI_TARGET_ALPHA, gamma = ACI_GAMMA): AciState {
  return { alpha, alphaT: alpha, gamma, n: 0, misses: 0, recent: "" };
}

/** One ACI step (Gibbs & Candès 2021, eq. 2), projected onto alpha_t <= ACI_ALPHA_MAX. Returns a new state. */
export function aciUpdate(s: AciState, err: 0 | 1): AciState {
  const recent = (s.recent + String(err)).slice(-ACI_ROLLING);
  return { ...s, alphaT: Math.min(ACI_ALPHA_MAX, s.alphaT + s.gamma * (s.alpha - err)), n: s.n + 1, misses: s.misses + err, recent };
}

/** alpha_t clamped for serving. */
export function effectiveAlpha(s: Pick<AciState, "alphaT">): number {
  return Math.min(ACI_ALPHA_CLAMP[1], Math.max(ACI_ALPHA_CLAMP[0], s.alphaT));
}

/**
 * Recalibrate a six-bin distribution so its (1 - alpha) quantile equals the input's (1 - alphaT) quantile:
 * F'_k = F_k^lambda, lambda = ln(1 - alpha) / ln(1 - alphaT). Identity when alphaT = alpha.
 */
export function recalibrateUpperTail(p: readonly number[], alphaT: number, alpha = ACI_TARGET_ALPHA): number[] {
  const a = Math.min(ACI_ALPHA_CLAMP[1], Math.max(ACI_ALPHA_CLAMP[0], alphaT));
  const lambda = Math.log(1 - alpha) / Math.log(1 - a);
  const F = cdf(p).map((v) => Math.min(1, Math.max(0, v)));
  F[N_BINS - 1] = 1;
  const G = F.map((v) => v ** lambda);
  return G.map((v, k) => Math.max(0, v - (k ? G[k - 1]! : 0)));
}

/** Index of the bin holding the (1 - alpha) quantile: the smallest k with F_k >= 1 - alpha. */
export function upperQuantileBin(p: readonly number[], alpha = ACI_TARGET_ALPHA): number {
  const F = cdf(p);
  for (let k = 0; k < N_BINS; k++) if (F[k]! >= 1 - alpha - 1e-12) return k;
  return N_BINS - 1;
}

export interface AciReport {
  targetCoverage: number;
  gamma: number;
  /** alpha_t (raw) and the clamped value used for serving. */
  alphaT: number;
  alphaServed: number;
  n: number;
  /** 1 - misses / n over all observations (null before the first). */
  longRunCoverage: number | null;
  /** Coverage over the last ACI_ROLLING observations. */
  rollingCoverage: number | null;
  rollingN: number;
  /** One-sided bound after n steps: long-run coverage >= targetCoverage - guaranteeBound. */
  guaranteeBound: number | null;
}

export function aciReport(s: AciState): AciReport {
  const rollMiss = [...s.recent].filter((c) => c === "1").length;
  const r4 = (v: number) => Math.round(v * 1e4) / 1e4;
  return {
    targetCoverage: 1 - s.alpha,
    gamma: s.gamma,
    alphaT: r4(s.alphaT),
    alphaServed: r4(effectiveAlpha(s)),
    n: s.n,
    longRunCoverage: s.n ? r4(1 - s.misses / s.n) : null,
    rollingCoverage: s.recent.length ? r4(1 - rollMiss / s.recent.length) : null,
    rollingN: s.recent.length,
    guaranteeBound: s.n ? r4((s.alpha + s.gamma) / (s.gamma * s.n)) : null,
  };
}

/**
 * The ACI upper bound for a base forecast, in minutes: the upper edge of the bin holding the (1 - alpha_t)
 * quantile. As in Gibbs & Candès, alpha_t <= 0 gives the trivial bound (infinity: never a miss), which keeps
 * alpha_t >= -gamma and the guarantee intact even though serving clamps alpha_t. (alpha_t >= 1, the empty
 * set, cannot happen with the projection; it is kept for completeness.)
 */
export function aciUpperBound(base: readonly number[], alphaT: number, binUpper: (k: number) => number): number {
  if (alphaT <= 0) return Infinity;
  if (alphaT >= 1) return 0;
  return binUpper(upperQuantileBin(base, alphaT));
}
