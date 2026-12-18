import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { describe, expect, it } from "vitest";
import { loadLineCsv, loadPositionCsv, StateGrid } from "../../src/ml/graph/features.js";
import { checkWeights, infer } from "../../src/ml/graph/infer.js";
import { network } from "../../src/ml/graph/network.js";
import { NUM_FEATURES, type GnnWeights } from "../../src/ml/graph/types.js";

/**
 * TypeScript inference vs PyTorch. The fixture is written by
 * `python -m shinkansleep_forecast.graph.parity` (forecast/); graph-train.yml also points GRAPH_PARITY_FIXTURE at a
 * fixture made from the freshly trained weights before it uploads them.
 */
const here = dirname(fileURLToPath(import.meta.url));
const path = process.env.GRAPH_PARITY_FIXTURE || join(here, "../fixtures/graph/parity.json");
const fx = JSON.parse(readFileSync(path, "utf8")) as {
  networkHash: string;
  start: number;
  nBins: number;
  linesCsv: string;
  positionsCsv: string;
  weights: GnnWeights;
  cases: { bin: number; featureSums: number[][]; p: number[][] }[];
};

describe("GNN parity: TypeScript infer.ts vs PyTorch", () => {
  const net = network();
  const grid = new StateGrid(net, fx.start, fx.nBins);
  loadLineCsv(grid, fx.linesCsv);
  loadPositionCsv(grid, fx.positionsCsv);

  it("uses the same network and valid weights", () => {
    expect(fx.networkHash).toBe(net.json.hash);
    expect(checkWeights(fx.weights, net)).toEqual([]);
  });

  it("builds the same features from the export rows", () => {
    for (const c of fx.cases) {
      const x = grid.features(c.bin);
      x.forEach((step, s) => {
        for (let f = 0; f < NUM_FEATURES; f++) {
          let sum = 0;
          for (let i = 0; i < net.numNodes; i++) sum += step[i * NUM_FEATURES + f]!;
          expect(Math.abs(sum - c.featureSums[s]![f]!), `bin ${c.bin} step ${s} feature ${f}`).toBeLessThan(1e-6);
        }
      });
    }
  });

  it("matches PyTorch's probabilities within 1e-6", () => {
    let worst = 0;
    for (const c of fx.cases) {
      const p = infer(net, fx.weights, grid.features(c.bin));
      expect(p.length).toBe(c.p.length);
      p.forEach((row, li) => row.forEach((v, k) => (worst = Math.max(worst, Math.abs(v - c.p[li]![k]!)))));
    }
    expect(worst).toBeLessThan(1e-6);
  });
});
