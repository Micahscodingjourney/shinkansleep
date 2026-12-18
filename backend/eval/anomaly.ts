/**
 * Re-fit the early trouble detector (docs/WAVE2.md section 2, J) on synthetic snapshot sequences:
 *
 *   npx tsx eval/anomaly.ts
 *
 * Chooses k on the grid, fits the logistic combiner (seeds 1-160 train, 161-240 validation), reports the held-out
 * test (seeds 1001-1120) and prints the ANOMALY_MODEL literal to paste into src/anomaly/model.ts.
 * `npm run eval` checks the committed model against the same backtest.
 */
import { detectorRows, evaluate, simulateSeeds, tune } from "../src/anomaly/backtest.js";

const range = (a: number, b: number) => Array.from({ length: b - a + 1 }, (_, i) => a + i);
const started = Date.now();
const train = simulateSeeds(range(1, 160));
const validation = simulateSeeds(range(161, 240));
const { best, grid } = tune(train, validation);
for (const g of grid) {
  const v = g.validation;
  console.log(
    `k=${g.k.toFixed(1)}  detect ${(v.detectionRate * 100).toFixed(1)}%  latency ${v.medianLatencyMin?.toFixed(1)} min  FA/100h ${v.falseAlarmsPer100h.toFixed(2)}  ECE ${v.ece.toFixed(4)}  objective ${g.objective.toFixed(3)}  coef ${JSON.stringify(g.model)}`,
  );
}
const test = simulateSeeds(range(1001, 1120)).map((run, i) => ({ run, rows: detectorRows(run, i, best.k) }));
console.log("test:", JSON.stringify(evaluate(test, best)));
console.log(`\nexport const ANOMALY_MODEL: AnomalyModel = ${JSON.stringify(best, null, 2)};\n(${((Date.now() - started) / 1000).toFixed(1)} s)`);
