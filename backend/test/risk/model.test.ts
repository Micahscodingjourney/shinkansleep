import { describe, expect, it } from "vitest";
import { sigmoid } from "../../src/ml/linalg.js";
import { dot, features, fitMap, fitRiskModel, hinge, LEVEL_HIGH, LEVEL_MEDIUM, predict, PRIOR_MODEL, PRIOR_W, riskLevel, type RiskInputs } from "../../src/risk/model.js";
import { recalibrateRisk } from "../../src/risk/service.js";
import { SYNTHETIC_TRUE_W, syntheticWindows } from "../../src/risk/synthetic.js";
import { LINE_THRESHOLDS } from "../../src/risk/thresholds.js";

const calm: RiskInputs = { gustMs: 8, rainMmH: 0, snowCmH: 0, warningLevel: 0, quake: false };
const prior = (x: RiskInputs, line: keyof typeof LINE_THRESHOLDS) => predict(PRIOR_MODEL, features(x, LINE_THRESHOLDS[line]));

describe("risk features and the documented prior", () => {
  it("hinge is 0 below half the threshold, 1 at it, capped at 2", () => {
    expect([0, 0.5, 0.75, 1, 1.5, 3].map(hinge)).toEqual([0, 0, 0.5, 1, 2, 2]);
  });

  it("calm weather is low risk on every kind of line", () => {
    for (const l of ["keiyo", "yamanote", "metroGinza", "tokaido"] as const) expect(riskLevel(prior(calm, l))).toBe("low");
  });

  it("Keiyo gusts of 22 m/s with a strong wind advisory: high", () => {
    const p = prior({ ...calm, gustMs: 22, warningLevel: 1 }, "keiyo");
    expect(p).toBeGreaterThanOrEqual(LEVEL_HIGH);
    expect(p).toBeLessThan(0.9);
  });

  it("the same storm barely touches an underground line", () => {
    expect(riskLevel(prior({ ...calm, gustMs: 25 }, "metroGinza"))).toBe("low");
    expect(prior({ ...calm, gustMs: 25 }, "metroGinza")).toBeLessThan(prior({ ...calm, gustMs: 25 }, "keiyo") / 4);
  });

  it("risk rises monotonically with gusts, rain, snow and warning level", () => {
    let last = 0;
    for (let g = 0; g <= 40; g += 2) {
      const p = prior({ ...calm, gustMs: g }, "musashino");
      expect(p).toBeGreaterThanOrEqual(last);
      last = p;
    }
    expect(prior({ ...calm, rainMmH: 60 }, "sobuRapid")).toBeGreaterThan(prior({ ...calm, rainMmH: 30 }, "sobuRapid"));
    expect(prior({ ...calm, snowCmH: 2 }, "yamanote")).toBeGreaterThanOrEqual(LEVEL_HIGH);
    expect(prior({ ...calm, warningLevel: 2 }, "keiyo")).toBeGreaterThan(prior({ ...calm, warningLevel: 1 }, "keiyo"));
  });

  it("a shindo 4+ quake alone makes it at least medium", () => {
    expect(prior({ ...calm, quake: true }, "yamanote")).toBeGreaterThanOrEqual(LEVEL_MEDIUM);
  });

  it("missing forecasts count as calm (warnings and quakes still work)", () => {
    const x = features({ gustMs: null, rainMmH: null, snowCmH: null, warningLevel: 2, quake: false }, LINE_THRESHOLDS.keiyo);
    expect(x).toEqual([1, 0, 0, 0, 2, 0, 0]);
  });
});

describe("fitting", () => {
  it("MAP keeps coefficients of all-zero columns at the prior", () => {
    const rows = syntheticWindows({ n: 6000, seed: 3 });
    const w = fitMap(rows.map((r) => r.x), rows.map((r) => r.y));
    expect(w[4]).toBeCloseTo(PRIOR_W[4]!, 10);
    expect(w[5]).toBeCloseTo(PRIOR_W[5]!, 10);
    // Informative columns move towards the truth.
    expect(Math.abs(w[0]! - SYNTHETIC_TRUE_W[0]!)).toBeLessThan(Math.abs(PRIOR_W[0]! - SYNTHETIC_TRUE_W[0]!));
  });

  it("ships a fitted, Platt-calibrated model when it beats the prior out of sample", () => {
    const rows = syntheticWindows({ n: 20_000, seed: 11 });
    const m = fitRiskModel(rows, new Date("2026-12-18T00:00:00Z"));
    expect(m.fit!.chosen).not.toBe("prior");
    expect(m.fit!.testLogLoss).toBeLessThan(m.fit!.priorLogLoss);
    expect(m.platt).not.toBeNull();
    expect(m.fittedAt).toBe("2026-12-18T00:00:00.000Z");
    // Calibration: predicted vs observed event rate on fresh data, within 2 points.
    const fresh = syntheticWindows({ n: 20_000, seed: 12 });
    const pBar = fresh.reduce((s, r) => s + predict(m, r.x), 0) / fresh.length;
    const yBar = fresh.reduce((s, r) => s + r.y, 0) / fresh.length;
    expect(Math.abs(pBar - yBar)).toBeLessThan(0.02);
  });

  it("keeps the prior with too few events, and says why", () => {
    const rows = syntheticWindows({ n: 300, seed: 5, w: [-7, 0, 0, 0, 0, 0, 0] });
    const m = fitRiskModel(rows, new Date());
    expect(m.source).toBe("prior");
    expect(m.w).toEqual([...PRIOR_W]);
    expect(m.fit!.reasons[0]).toMatch(/not enough events/);
  });

  it("keeps the prior when the data agree with it (nothing to gain)", () => {
    const rows = syntheticWindows({ n: 20_000, seed: 21, w: PRIOR_W });
    const m = fitRiskModel(rows, new Date());
    // Whatever is chosen must not be worse than the prior out of sample.
    expect(m.fit!.testLogLoss).toBeLessThanOrEqual(m.fit!.priorLogLoss);
  });
});

describe("ACI recalibration of the served risk", () => {
  it("is the identity at the target level and can only raise the risk", () => {
    for (const p of [0, 0.03, 0.2, 0.5, 0.9, 1]) {
      expect(recalibrateRisk(p, 0.1)).toBeCloseTo(p, 10);
      expect(recalibrateRisk(p, 0.4)).toBeCloseTo(p, 10); // alpha_t above target: never thinner
      expect(recalibrateRisk(p, 0.03)).toBeGreaterThanOrEqual(p - 1e-12);
    }
    expect(recalibrateRisk(0.1, 0.02)).toBeGreaterThan(0.3);
  });

  it("matches 1 - (1 - p)^lambda", () => {
    const lambda = Math.log(0.9) / Math.log(1 - 0.05);
    expect(recalibrateRisk(0.15, 0.05)).toBeCloseTo(1 - 0.85 ** lambda, 10);
    expect(sigmoid(dot(PRIOR_W, [1, 0, 0, 0, 0, 0, 0]))).toBeCloseTo(0.039, 3);
  });
});
