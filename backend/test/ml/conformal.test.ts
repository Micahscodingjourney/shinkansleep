import { describe, expect, it } from "vitest";
import { aciReport, aciUpdate, aciUpperBound, newAciState, recalibrateUpperTail, upperQuantileBin } from "../../src/ml/conformal.js";
import { BASE_SHAPE, binUpper, cdf, N_BINS } from "../../src/ml/distribution.js";
import { rng } from "../../src/ml/linalg.js";

const sample = (r: () => number, p: readonly number[]) => {
  const u = r();
  let s = 0;
  for (let k = 0; k < p.length; k++) if (u < (s += p[k]!)) return k;
  return p.length - 1;
};

/** True delay distribution drifting between a calm and a stormy regime (heavier tail), period 4000 steps. */
const truthAt = (t: number) => {
  const w = 0.5 + 0.5 * Math.sin((2 * Math.PI * t) / 4000);
  const calm = [0.9, 0.06, 0.02, 0.01, 0.007, 0.003];
  const storm = [0.45, 0.15, 0.1, 0.12, 0.1, 0.08];
  return calm.map((c, k) => (1 - w) * c + w * storm[k]!);
};

/** Delay in minutes for bin k (uniform within the bin; 60-120 for the last). */
const minutesIn = (r: () => number, k: number) => {
  const lo = [0, 5, 10, 15, 30, 60][k]!;
  const hi = k < 5 ? [5, 10, 15, 30, 60][k]! : 120;
  return lo + r() * (hi - lo);
};

describe("Adaptive Conformal Inference (Gibbs & Candès 2021)", () => {
  it("hits 90% long-run coverage of the upper bound under distribution shift, where the fixed quantile does not", () => {
    const r = rng(42);
    const T = 20_000;
    let s = newAciState();
    let rawMiss = 0;
    for (let t = 0; t < T; t++) {
      const y = minutesIn(r, sample(r, truthAt(t)));
      const base = BASE_SHAPE; // a fixed, miscalibrated forecast
      const bound = aciUpperBound(base, s.alphaT, binUpper);
      if (y >= binUpper(upperQuantileBin(base, 0.1))) rawMiss++;
      s = aciUpdate(s, y >= bound ? 1 : 0);
    }
    const rep = aciReport(s);
    // Deterministic one-sided guarantee: coverage >= 0.9 - (alpha + gamma) / (gamma T) ~ 0.9 - 0.001.
    expect(rep.guaranteeBound!).toBeLessThan(0.002);
    expect(rep.longRunCoverage!).toBeGreaterThanOrEqual(0.9 - rep.guaranteeBound!);
    // And it is not conservative here: the target is hit within 0.01.
    expect(Math.abs(rep.longRunCoverage! - 0.9)).toBeLessThan(0.01);
    // The fixed 90% quantile of the miscalibrated forecast is far off target.
    expect(Math.abs(1 - rawMiss / T - 0.9)).toBeGreaterThan(0.03);
  });

  it("is exact on a calibrated, stationary stream too (no harm when the forecast is right)", () => {
    const r = rng(7);
    let s = newAciState();
    const p = [0.5, 0.2, 0.1, 0.1, 0.06, 0.04];
    for (let t = 0; t < 30_000; t++) {
      const y = minutesIn(r, sample(r, p));
      s = aciUpdate(s, y >= aciUpperBound(p, s.alphaT, binUpper) ? 1 : 0);
    }
    expect(Math.abs(aciReport(s).longRunCoverage! - 0.9)).toBeLessThan(0.01);
  });

  it("tracks the recent regime: rolling coverage near 90% after a shift", () => {
    const r = rng(3);
    let s = newAciState();
    const calm = [0.9, 0.06, 0.02, 0.01, 0.007, 0.003];
    const storm = [0.3, 0.15, 0.1, 0.15, 0.15, 0.15];
    for (let t = 0; t < 6000; t++) {
      const y = minutesIn(r, sample(r, t < 3000 ? calm : storm));
      s = aciUpdate(s, y >= aciUpperBound(calm, s.alphaT, binUpper) ? 1 : 0);
    }
    const rep = aciReport(s);
    expect(rep.rollingN).toBe(500);
    expect(Math.abs(rep.rollingCoverage! - 0.9)).toBeLessThan(0.05);
    expect(s.alphaT).toBeLessThan(0.1); // widened
  });

  it("recalibrates the served distribution so its 90% quantile is the base's (1 - alpha_t) quantile", () => {
    const p = [0.6, 0.2, 0.08, 0.06, 0.04, 0.02];
    for (const alphaT of [0.01, 0.03, 0.05, 0.1, 0.2, 0.35]) {
      const q = recalibrateUpperTail(p, alphaT);
      expect(q.reduce((a, b) => a + b, 0)).toBeCloseTo(1, 12);
      expect(q.every((v) => v >= 0)).toBe(true);
      expect(upperQuantileBin(q, 0.1)).toBe(upperQuantileBin(p, alphaT));
    }
    expect(recalibrateUpperTail(p, 0.1).map((v) => Math.round(v * 1e12) / 1e12)).toEqual(p);
    // Lower alpha_t fattens the tail: P(>= 30) grows.
    const tail = (x: number[]) => x[4]! + x[5]!;
    expect(tail(recalibrateUpperTail(p, 0.02))).toBeGreaterThan(tail(p));
    expect(tail(recalibrateUpperTail(p, 0.3))).toBeLessThan(tail(p));
    expect(cdf(recalibrateUpperTail(p, 0.02))[N_BINS - 1]).toBeCloseTo(1, 12);
  });

  it("uses the trivial bound below 0 and projects alpha_t <= 0.5 (fail-safe, one-sided)", () => {
    expect(aciUpperBound(BASE_SHAPE, -0.01, binUpper)).toBe(Infinity);
    expect(aciUpperBound(BASE_SHAPE, 1.01, binUpper)).toBe(0);
    let s = newAciState();
    for (let i = 0; i < 5000; i++) s = aciUpdate(s, aciUpperBound(BASE_SHAPE, s.alphaT, binUpper) === Infinity ? 0 : 1);
    expect(s.alphaT).toBeGreaterThanOrEqual(-s.gamma);
    // Always covered (a coarse bound): alpha_t stops at 0.5 instead of drifting to empty sets.
    let c = newAciState();
    for (let i = 0; i < 5000; i++) c = aciUpdate(c, 0);
    expect(c.alphaT).toBe(0.5);
    expect(aciReport(c).longRunCoverage).toBe(1);
  });
});
