import { describe, expect, it } from "vitest";
import { applyIsotonic, applyPlatt, fitCalibrator, applyCalibrator, fitIsotonic, fitPlatt, vennAbers, chooseCalibrator } from "../../src/ml/calibration.js";
import { fitGbdt, predictGbdt } from "../../src/ml/gbdt.js";
import { gaussian, rng, sigmoid } from "../../src/ml/linalg.js";
import { brier, brierSkill, ece, logLoss, prAuc, reliability, rocAuc } from "../../src/ml/metrics.js";
import { fitOrdinal, objective, packParams, predictExceedance, thresholds, type OrdinalParams } from "../../src/ml/ordinal.js";
import { priorParams, priorWeights } from "../../src/ml/prior.js";
import { sampleOrdinalDataset } from "../../src/ml/synthetic.js";
import { explain } from "../../src/ml/explain.js";
import { featureIndex, N_FEATURES } from "../../src/ml/features.js";

const truth: OrdinalParams = {
  w: Float64Array.from([0.8, -0.5, 1.2, 0.3, -0.9, 0.6]),
  a: [1.0, Math.log(0.8), Math.log(1.1)],
  d: Float64Array.from([0, 0, 0, 0.4, -0.2, 0.1, -0.3, 0.2, 0]),
};
const weakPrior = { w: new Float64Array(6), a: [0, 0, 0] as [number, number, number], sigma: 10, s: 10, tau: 2 };

describe("ordinal model", () => {
  it("analytic gradient and Hessian match finite differences (censored likelihood)", () => {
    const { rows } = sampleOrdinalDataset({ n: 60, truth, nLines: 3, seed: 3, censoredLines: [1] });
    rows.push({ x: rows[0]!.x, lineIdx: 2, label: { lo: 1, hi: 3 }, weight: 2 }, { x: rows[1]!.x, lineIdx: 0, label: { lo: 2, hi: 3 } });
    const prior = { ...weakPrior, w: Float64Array.from([0.1, 0, 0, 0.2, 0, 0]), sigma: 1.5, tau: 0.7 };
    const r = rng(9);
    const v = packParams(truth).map((x) => x + 0.3 * gaussian(r));
    const o = objective(v, rows, prior, 3, true);
    const n = v.length;
    let maxG = 0;
    let maxH = 0;
    for (let i = 0; i < n; i++) {
      const h = 1e-6;
      const vp = Float64Array.from(v);
      vp[i]! += h;
      const vm = Float64Array.from(v);
      vm[i]! -= h;
      const op = objective(vp, rows, prior, 3, false);
      const om = objective(vm, rows, prior, 3, false);
      maxG = Math.max(maxG, Math.abs((op.f - om.f) / (2 * h) - o.g[i]!));
      for (let j = 0; j < n; j++) maxH = Math.max(maxH, Math.abs((op.g[j]! - om.g[j]!) / (2 * h) - o.H![j * n + i]!));
    }
    expect(maxG).toBeLessThan(1e-5);
    expect(maxH).toBeLessThan(1e-4);
  });

  it("recovers known coefficients from synthetic data (abs error < 0.1)", () => {
    const { rows } = sampleOrdinalDataset({ n: 30_000, truth, nLines: 3, seed: 11 });
    const fit = fitOrdinal(rows, weakPrior, 3);
    expect(fit.converged).toBe(true);
    for (let i = 0; i < 6; i++) expect(Math.abs(fit.params.w[i]! - truth.w[i]!)).toBeLessThan(0.1);
    for (let l = 0; l < 3; l++) {
      const a = thresholds(fit.params, l);
      const b = thresholds(truth, l);
      for (let k = 0; k < 3; k++) expect(Math.abs(a[k]! - b[k]!)).toBeLessThan(0.1);
    }
  });

  it("still learns the shared slope when one line only reveals 30+ (interval censoring)", () => {
    const { rows } = sampleOrdinalDataset({ n: 30_000, truth, nLines: 3, seed: 12, censoredLines: [2] });
    const fit = fitOrdinal(rows, weakPrior, 3);
    for (let i = 0; i < 6; i++) expect(Math.abs(fit.params.w[i]! - truth.w[i]!)).toBeLessThan(0.12);
    const a = thresholds(fit.params, 2);
    expect(Math.abs(a[2] - thresholds(truth, 2)[2])).toBeLessThan(0.15);
  });

  it("never lets the exceedance curves cross", () => {
    const r = rng(5);
    for (let i = 0; i < 200; i++) {
      const q: OrdinalParams = { w: Float64Array.from({ length: 6 }, () => gaussian(r) * 3), a: [gaussian(r) * 3, gaussian(r) * 3, gaussian(r) * 3], d: Float64Array.from({ length: 9 }, () => gaussian(r) * 3) };
      const p = predictExceedance(q, Float64Array.from({ length: 6 }, () => gaussian(r)), i % 3);
      expect(p[0]).toBeGreaterThanOrEqual(p[1]);
      expect(p[1]).toBeGreaterThanOrEqual(p[2]);
    }
  });

  it("with no data the MAP fit is the heuristic prior (cold start)", () => {
    const prior = { ...weakPrior, w: Float64Array.from([0.5, 0, 0, 0, 0, 0]), a: [2, 0, 0] as [number, number, number], sigma: 1 };
    const fit = fitOrdinal([], prior, 3);
    expect(fit.params.w[0]).toBeCloseTo(0.5);
    expect(fit.params.a[0]).toBeCloseTo(2);
  });
});

describe("heuristic prior", () => {
  it("encodes base rates and the documented multipliers", () => {
    const { w, theta } = priorWeights();
    expect(w).toHaveLength(N_FEATURES);
    const x = new Float64Array(N_FEATURES);
    x[featureIndex("line_tokaido")] = 1;
    const p = predictExceedance(priorParams(), x, 0);
    expect(p[0]).toBeCloseTo(0.04, 3);
    expect(p[1]).toBeCloseTo(0.025, 3);
    expect(p[2]).toBeCloseTo(0.01, 3);
    expect(theta).toHaveLength(3);
    const snow = Float64Array.from(x);
    snow[featureIndex("heavy_snow")] = 1;
    snow[featureIndex("snow_event")] = 1;
    const ps = predictExceedance(priorParams(), snow, 0)[2];
    expect(ps / (1 - ps) / (0.01 / 0.99)).toBeCloseTo(6, 1);
  });
  it("explains a forecast with the top drivers", () => {
    const { w } = priorWeights();
    const x = new Float64Array(N_FEATURES);
    x[featureIndex("heavy_snow")] = 1;
    x[featureIndex("snow_event")] = 1;
    x[featureIndex("peak_morning")] = 1;
    const d = explain(w, x, new Float64Array(N_FEATURES));
    expect(d[0]).toMatchObject({ feature: "heavy_snow", direction: "up", text: "Heavy snow is forecast along the line." });
    expect(d.length).toBeLessThanOrEqual(3);
  });
});

describe("calibration", () => {
  const r = rng(21);
  const n = 20_000;
  const scores = new Float64Array(n);
  const y = new Uint8Array(n);
  for (let i = 0; i < n; i++) {
    scores[i] = gaussian(r) * 1.5 - 2;
    y[i] = r() < sigmoid(0.5 * scores[i]! - 0.7) ? 1 : 0; // miscalibrated scores
  }
  it("Platt recovers the true mapping", () => {
    const p = fitPlatt(scores, y);
    expect(Math.abs(p.a - 0.5)).toBeLessThan(0.08);
    expect(Math.abs(p.b + 0.7)).toBeLessThan(0.15);
    expect(applyPlatt(p, 0)).toBeCloseTo(sigmoid(-0.7), 1);
  });
  it("isotonic is monotone and calibrated ECE < 0.02", () => {
    const m = fitIsotonic(scores, y);
    for (let i = 1; i < m.y.length; i++) expect(m.y[i]!).toBeGreaterThanOrEqual(m.y[i - 1]!);
    const p = Float64Array.from(scores, (s) => applyIsotonic(m, s));
    expect(ece(p, y)).toBeLessThan(0.02);
    const raw = Float64Array.from(scores, (s) => sigmoid(s));
    expect(ece(raw, y)).toBeGreaterThan(0.05);
  });
  it("Venn-Abers gives an interval that brackets the truth and narrows with data", () => {
    const small = vennAbers(scores.slice(0, 100), y.slice(0, 100), 0);
    const big = vennAbers(scores.slice(0, 5000), y.slice(0, 5000), 0);
    expect(small.p0).toBeLessThanOrEqual(small.p1);
    expect(big.p1 - big.p0).toBeLessThan(small.p1 - small.p0);
    expect(big.p).toBeGreaterThan(0.2);
    expect(big.p).toBeLessThan(0.45);
  });
  it("chooses isotonic only with enough events and stores a bounded sample", () => {
    expect(chooseCalibrator(199)).toBe("platt");
    expect(chooseCalibrator(200)).toBe("isotonic");
    const c = fitCalibrator(scores, y);
    expect(c.kind).toBe("isotonic");
    expect(c.calScores.length).toBeLessThanOrEqual(800);
    const out = applyCalibrator(c, 0);
    expect(out.interval[0]).toBeLessThanOrEqual(out.p);
    expect(out.interval[1]).toBeGreaterThanOrEqual(out.p);
    expect(Math.abs(out.p - sigmoid(-0.7))).toBeLessThan(0.05);
  });
});

describe("metrics", () => {
  const p = Float64Array.from([0.1, 0.4, 0.35, 0.8]);
  const y = Uint8Array.from([0, 0, 1, 1]);
  it("match hand-computed values", () => {
    expect(brier(p, y)).toBeCloseTo((0.01 + 0.16 + 0.4225 + 0.04) / 4, 10);
    expect(logLoss(p, y)).toBeCloseTo(-(Math.log(0.9) + Math.log(0.6) + Math.log(0.35) + Math.log(0.8)) / 4, 10);
    expect(rocAuc(p, y)).toBeCloseTo(0.75, 10); // pairs: (0.35>0.1 yes, 0.35>0.4 no, 0.8>both) = 3/4
    // AP: ranks 0.8(1) 0.4(0) 0.35(1) 0.1(0): precision at recall 0.5 = 1, at 1.0 = 2/3
    expect(prAuc(p, y)).toBeCloseTo(0.5 * 1 + 0.5 * (2 / 3), 10);
    expect(brierSkill(p, y, Float64Array.from([0.5, 0.5, 0.5, 0.5]))).toBeCloseTo(1 - brier(p, y) / 0.25, 10);
    const rel = reliability(p, y, 2);
    expect(rel.map((b) => b.count)).toEqual([2, 2]);
    expect(rel[0]!.binMean).toBeCloseTo(0.225, 10);
    expect(rel[1]!.binMean).toBeCloseTo(0.6, 10);
    expect(rel[0]!.observedRate).toBe(0.5);
    expect(ece(p, y, 2)).toBeCloseTo(0.5 * 0.275 + 0.5 * 0.1, 10);
  });
});

describe("gbdt challenger", () => {
  it("learns an interaction a linear model cannot", () => {
    const r = rng(4);
    const X: Float64Array[] = [];
    const y: number[] = [];
    for (let i = 0; i < 4000; i++) {
      const x = Float64Array.from([r() < 0.5 ? 1 : 0, r() < 0.5 ? 1 : 0, gaussian(r)]);
      X.push(x);
      y.push(r() < (x[0] === 1 && x[1] === 1 ? 0.7 : 0.05) ? 1 : 0);
    }
    const m = fitGbdt(X, Uint8Array.from(y), { rounds: 60, depth: 2, learningRate: 0.2 });
    expect(predictGbdt(m, [1, 1, 0])).toBeGreaterThan(0.55);
    expect(predictGbdt(m, [1, 0, 0])).toBeLessThan(0.15);
  });
});

