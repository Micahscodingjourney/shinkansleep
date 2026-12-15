/**
 * Delay model CLI on real logged history (DATABASE_URL or HISTORY_FILE).
 *
 *   npm run ml:backtest -- [--from 2026-09-01] [--to 2026-12-01] [--synthetic]
 *       rolling-origin backtest; writes backend/reports/backtest-<date>.json
 *   npm run ml:train -- [--days 120]
 *       trains, applies the ship gate and regression guard, stores the artifact in kv_store
 *       (the same as POST /v1/admin/retrain, for running outside the web instance)
 */
import { mkdirSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { openHistoryStorage } from "../src/history/setup.js";
import { KvModelArtifactStore } from "../src/ml/artifact.js";
import { runBacktest, serializableReport } from "../src/ml/backtest.js";
import { buildDataset } from "../src/ml/dataset.js";
import { loadSlice, sliceFromRows } from "../src/ml/labels.js";
import { generateSyntheticHistory } from "../src/ml/synthetic.js";
import { DAY_MS } from "../src/ml/time.js";
import { chooseSigma, retrain } from "../src/ml/train.js";

const here = dirname(fileURLToPath(import.meta.url));
const [cmd, ...rest] = process.argv.slice(2);
const arg = (name: string) => {
  const i = rest.indexOf(`--${name}`);
  return i >= 0 ? rest[i + 1] : undefined;
};

async function main() {
  const storage = await openHistoryStorage({ databaseUrl: process.env.DATABASE_URL || null, historyFile: process.env.HISTORY_FILE || null });
  try {
    if (cmd === "backtest") {
      const to = arg("to") ? new Date(arg("to")!) : new Date();
      const from = arg("from") ? new Date(arg("from")!) : new Date(to.getTime() - 120 * DAY_MS);
      const slice = rest.includes("--synthetic")
        ? sliceFromRows(generateSyntheticHistory({ from, to, seed: 1 }))
        : await loadSlice(storage.history, new Date(from.getTime() - 8 * DAY_MS), to);
      const rows = buildDataset(slice, { from, to, maxRows: 60_000 });
      if (rows.length < 200) throw new Error(`only ${rows.length} labelled rows between ${from.toISOString()} and ${to.toISOString()}`);
      const { sigma, scores } = chooseSigma(rows);
      const report = { ...serializableReport(runBacktest(rows, { sigma })), sigmaScores: scores };
      const dir = join(here, "../reports");
      mkdirSync(dir, { recursive: true });
      const file = join(dir, `backtest-${new Date().toISOString().slice(0, 10)}.json`);
      writeFileSync(file, JSON.stringify(report, null, 2));
      for (const r of report.results) {
        console.log(`${r.horizon.padEnd(8)} P(>=${r.threshold})  n=${r.model.n}  Brier ${r.model.brier}  ECE ${r.model.ece}  BSS clim ${r.model.bssClimatology}  BSS prior ${r.model.bssPrior}`);
      }
      console.log(`ship gate: ${report.shipGate.passed ? "PASS" : "not passed"} ${report.shipGate.reasons.join("; ")}\nwrote ${file}`);
    } else if (cmd === "train") {
      const days = Number(arg("days") ?? process.env.ML_TRAIN_DAYS ?? 120);
      const result = await retrain({ history: storage.history, artifacts: new KvModelArtifactStore(storage.kv), now: () => new Date(), logger: console }, { days });
      const { backtest: _b, ...summary } = result;
      console.log(JSON.stringify(summary, null, 2));
      if (storage.history.kind === "memory") console.warn("history is in memory (no DATABASE_URL): the artifact was not persisted");
    } else {
      console.error("usage: tsx eval/ml.ts backtest|train [--from D] [--to D] [--days N] [--synthetic]");
      process.exitCode = 2;
    }
  } finally {
    await storage.close();
  }
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
