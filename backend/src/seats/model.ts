/**
 * Hierarchical Beta-Binomial seat model (docs/WAVE2.md §6).
 *
 *   level 1 (line):  δ = logit(m_L) − logit(μ̄), m_L = (κ_L·μ̄ + s) / (κ_L + s + f)
 *   level 2 (car c): p_c ~ Beta(κ_c·μ'_c + s_c, κ_c·(1 − μ'_c) + f_c), μ'_c = σ(logit(μ_c) + δ_{−c})
 *
 * μ_c is the prior mean for the car (prior.ts / shinkansen.ts). Rider reports ("got a seat" = s,
 * "standing" = f; decayed and similarity-weighted by stats.ts) shift the whole train first, so a
 * car with no reports still learns from its neighbours (partial pooling); the line shift for car c
 * leaves out car c's own reports (δ_{−c}) so they are not counted twice. pSeat = posterior mean.
 */

/** Prior strength of a car's prior mean, in reports. Weak: a handful of reports moves it. */
export const KAPPA_CAR = 6;
/** Prior strength of the line-level shift. */
export const KAPPA_LINE = 10;

export interface Counts {
  s: number;
  f: number;
}

export interface CarPosteriorInput {
  car: number;
  mu: number;
}

export interface CarPosterior {
  car: number;
  pSeat: number;
  /** Prior mean after the line-level shift. */
  pooledMu: number;
  /** This car's own effective reports. */
  n: number;
}

const logit = (p: number) => Math.log(p / (1 - p));
const sigmoid = (x: number) => 1 / (1 + Math.exp(-x));
const clampP = (p: number) => Math.min(0.99, Math.max(0.01, p));

/**
 * Posterior means per car. `carCounts` holds each car's reports; `unassigned` holds reports
 * without a (valid) car, which only inform the line level.
 */
export function posterior(priors: readonly CarPosteriorInput[], carCounts: ReadonlyMap<number, Counts>, unassigned: Counts = { s: 0, f: 0 }): CarPosterior[] {
  if (priors.length === 0) return [];
  const muBar = clampP(priors.reduce((a, p) => a + p.mu, 0) / priors.length);
  let totalS = unassigned.s;
  let totalF = unassigned.f;
  for (const p of priors) {
    const c = carCounts.get(p.car);
    if (c) {
      totalS += c.s;
      totalF += c.f;
    }
  }
  return priors.map((p) => {
    const own = carCounts.get(p.car) ?? { s: 0, f: 0 };
    const s = totalS - own.s;
    const f = totalF - own.f;
    const mL = clampP((KAPPA_LINE * muBar + s) / (KAPPA_LINE + s + f));
    const delta = logit(mL) - logit(muBar);
    const pooledMu = clampP(sigmoid(logit(clampP(p.mu)) + delta));
    const alpha = KAPPA_CAR * pooledMu + own.s;
    const beta = KAPPA_CAR * (1 - pooledMu) + own.f;
    return { car: p.car, pSeat: clampP(alpha / (alpha + beta)), pooledMu, n: own.s + own.f };
  });
}
