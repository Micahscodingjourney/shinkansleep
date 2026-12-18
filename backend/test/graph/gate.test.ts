import { describe, expect, it } from "vitest";
import { StateGrid } from "../../src/ml/graph/features.js";
import { evaluateGraphGate, fitBaseline, GATE_MIN_ORIGINS } from "../../src/ml/graph/gate.js";
import { infer } from "../../src/ml/graph/infer.js";
import { network } from "../../src/ml/graph/network.js";
import { blockDelay, persistenceWeights } from "./support.js";

const net = network();
const START = Date.parse("2026-12-01T00:00:00Z");
const NOW = new Date("2026-12-18T00:00:00Z");

function blockGrid(days: number): StateGrid {
  const g = new StateGrid(net, START, days * 96);
  for (let b = 0; b < g.nBins; b++)
    net.lines.forEach((line, li) => g.setLine(line, START + b * 15 * 60_000, blockDelay(li, b), blockDelay(li, b) ? "delayed" : "normal"));
  return g;
}

describe("GNN backtest gate", () => {
  it("fits the baseline: persistence pi and per-line rates q", () => {
    const g = blockGrid(4);
    const b = fitBaseline(g, g.nBins);
    // Blocks of 32 bins: a delay is still there 1 bin later 31 times out of 32.
    expect(b.pi[0]).toBeGreaterThan(0.9);
    expect(b.pi[2]).toBeLessThan(b.pi[0]!);
    for (const row of b.q) for (const q of row) expect(q > 0 && q < 0.2).toBe(true);
  });

  it("the hand-made weights predict ~1 exactly where the block is still on at the horizon", () => {
    const g = blockGrid(1);
    for (const b of [20, 40, 63]) {
      const p = infer(net, persistenceWeights(net), g.features(b));
      net.lines.forEach((_, li) => [1, 2, 4].forEach((k, j) => expect(p[li]![j]! > 0.5, `${li} ${b} ${k}`).toBe(blockDelay(li, b) > 0 && blockDelay(li, b + k) > 0)));
    }
  });

  it("serves a model that beats the baseline out of sample", () => {
    const g = blockGrid(6);
    const gate = evaluateGraphGate(g, persistenceWeights(net), 2 * 96, NOW);
    expect(gate.origins).toBeGreaterThanOrEqual(GATE_MIN_ORIGINS);
    expect(gate.useModel).toBe(true);
    for (const h of gate.horizons) expect(h.brierModel).toBeLessThan(h.brierBaseline);
    expect(gate.from).toBe("2026-12-03T00:00:00.000Z");
  });

  it("refuses a model that does not beat the baseline", () => {
    const g = blockGrid(6);
    const gate = evaluateGraphGate(g, persistenceWeights(net, 0, [-12]), 2 * 96, NOW); // always ~0
    expect(gate.useModel).toBe(false);
    expect(gate.reason).toMatch(/not below the baseline/);
  });

  it("refuses with too few origins or too few delays", () => {
    const g = blockGrid(3);
    expect(evaluateGraphGate(g, persistenceWeights(net), 3 * 96 - 40, NOW).reason).toMatch(/scored origins/);
    const calm = new StateGrid(net, START, 6 * 96);
    for (let b = 0; b < calm.nBins; b++) for (const line of net.lines) calm.setLine(line, START + b * 15 * 60_000, 0, "normal");
    expect(evaluateGraphGate(calm, persistenceWeights(net), 2 * 96, NOW).reason).toMatch(/delays at \+15/);
  });
});
