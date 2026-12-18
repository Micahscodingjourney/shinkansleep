/**
 * Suspension-risk eval (docs/WAVE2.md §4), offline and deterministic. Called from eval/run.ts.
 *
 *  1. Fit on synthetic history: the shipped model must beat the prior out of sample, and be calibrated.
 *  2. Too little history keeps the documented prior.
 *  3. Golden scenarios for the prior (Keiyo storm, underground line, quake, heavy rain, calm).
 *  4. Label-conditional ACI under drift: the model under-predicts a stormier regime; ACI must bring the
 *     share of disruptions flagged "medium" or higher back to >= 90%, and never lower a served risk.
 *  5. Parser fixtures (JMA bosai, P2P地震情報).
 */
import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { aciReport, aciUpdate, newAciState } from "../src/ml/conformal.js";
import { rng } from "../src/ml/linalg.js";
import { parseJmaWarnings } from "../src/risk/jma.js";
import { brier, features, fitRiskModel, LEVEL_HIGH, LEVEL_MEDIUM, logLoss, predict, PRIOR_MODEL, PRIOR_W, type RiskInputs } from "../src/risk/model.js";
import { parseP2PQuakes } from "../src/risk/quake.js";
import { recalibrateRisk, RISK_ACI_GAMMA } from "../src/risk/service.js";
import { syntheticWindows } from "../src/risk/synthetic.js";
import { LINE_THRESHOLDS } from "../src/risk/thresholds.js";
import type { LineId } from "../src/types.js";

type GateFn = (name: string, value: number, op: ">=" | "<=" | "==", target: number) => void;
type TableFn = (header: string[], rows: (string | number)[][]) => string;

const here = dirname(fileURLToPath(import.meta.url));
const f4 = (v: number) => v.toFixed(4);

/** Expected calibration error over 10 equal-width bins. */
function ece(p: number[], y: number[]): number {
  const bins = Array.from({ length: 10 }, () => ({ n: 0, p: 0, y: 0 }));
  p.forEach((v, i) => {
    const b = bins[Math.min(9, Math.floor(v * 10))]!;
    b.n++;
    b.p += v;
    b.y += y[i]!;
  });
  return bins.reduce((s, b) => s + (b.n ? (b.n / p.length) * Math.abs(b.p / b.n - b.y / b.n) : 0), 0);
}

export function evalRisk(gate: GateFn, table: TableFn): Record<string, unknown> {
  const now = new Date("2026-12-18T00:00:00Z");
  // 1. Fit and calibration.
  const rows = syntheticWindows({ n: 30_000, seed: 101 });
  const m = fitRiskModel(rows, now);
  const fresh = syntheticWindows({ n: 30_000, seed: 202 });
  const y = fresh.map((r) => r.y);
  const pm = fresh.map((r) => predict(m, r.x));
  const pp = fresh.map((r) => predict(PRIOR_MODEL, r.x));
  const fit = { chosen: m.fit?.chosen, version: m.version, model: { logLoss: logLoss(pm, y), brier: brier(pm, y), ece: ece(pm, y) }, prior: { logLoss: logLoss(pp, y), brier: brier(pp, y), ece: ece(pp, y) } };
  console.log(`\n## Suspension risk (synthetic, ${rows.length} training windows, ${fresh.length} fresh)\n`);
  console.log(table(["forecaster", "logloss", "Brier", "ECE"], [
    [`shipped (${m.fit?.chosen})`, f4(fit.model.logLoss), f4(fit.model.brier), f4(fit.model.ece)],
    ["prior", f4(fit.prior.logLoss), f4(fit.prior.brier), f4(fit.prior.ece)],
  ]));
  gate("risk: shipped model beats the prior (fresh log loss)", fit.prior.logLoss - fit.model.logLoss, ">=", 0);
  gate("risk: shipped model ECE", fit.model.ece, "<=", 0.02);
  // 2. Little history keeps the prior.
  const few = fitRiskModel(syntheticWindows({ n: 400, seed: 7, w: [-7, 0, 0, 0, 0, 0, 0] }), now);
  gate("risk: too few events keeps the prior", few.source === "prior" && few.w.every((v, i) => v === PRIOR_W[i]) ? 1 : 0, "==", 1);

  // 3. Golden scenarios for the prior.
  const calm: RiskInputs = { gustMs: 7, rainMmH: 0, snowCmH: 0, warningLevel: 0, quake: false };
  const scenarios: { name: string; line: LineId; x: RiskInputs; lo: number; hi: number }[] = [
    { name: "Keiyo, 22 m/s gusts + wind advisory", line: "keiyo", x: { ...calm, gustMs: 22, warningLevel: 1 }, lo: LEVEL_HIGH, hi: 0.95 },
    { name: "Ginza (underground), 25 m/s gusts", line: "metroGinza", x: { ...calm, gustMs: 25 }, lo: 0, hi: LEVEL_MEDIUM },
    { name: "Yamanote, shindo 4 quake", line: "yamanote", x: { ...calm, quake: true }, lo: LEVEL_MEDIUM, hi: 1 },
    { name: "Sobu Rapid, 60 mm/h rain + heavy rain warning", line: "sobuRapid", x: { ...calm, rainMmH: 60, warningLevel: 2 }, lo: LEVEL_HIGH, hi: 1 },
    { name: "Tokaido Shinkansen, calm", line: "tokaido", x: calm, lo: 0, hi: LEVEL_MEDIUM },
    { name: "Yamanote, 2 cm/h snow", line: "yamanote", x: { ...calm, snowCmH: 2 }, lo: LEVEL_HIGH, hi: 1 },
  ];
  const golden = scenarios.map((s) => {
    const p = predict(PRIOR_MODEL, features(s.x, LINE_THRESHOLDS[s.line]));
    return { ...s, p, ok: p >= s.lo && p < s.hi };
  });
  console.log(`\n## Risk prior: golden scenarios\n`);
  console.log(table(["scenario", "p", "expected", "ok"], golden.map((g) => [g.name, f4(g.p), `[${g.lo}, ${g.hi})`, g.ok ? "yes" : "NO"])));
  gate("risk: golden scenarios", golden.filter((g) => g.ok).length, "==", golden.length);

  // 4. ACI under drift: the truth's intercept climbs by +1.5 over the stream; the model is the prior.
  const T = 60_000;
  const stream = syntheticWindows({ n: T, seed: 303, intercept: (i) => -3.2 + 1.5 * (i / T) + 0.8 });
  let aci = newAciState(0.1, RISK_ACI_GAMMA);
  let events = 0;
  let rawHits = 0;
  let lowered = 0;
  const r = rng(9);
  for (const row of stream) {
    const base = predict(PRIOR_MODEL, row.x);
    const served = recalibrateRisk(base, Math.min(0.5, Math.max(0.002, aci.alphaT)));
    if (served < base - 1e-12) lowered++;
    if (!row.y) continue;
    // Events only (label-conditional ACI); a random 50% arrive late / are unresolvable, as in production.
    if (r() < 0.5) continue;
    events++;
    if (base >= LEVEL_MEDIUM) rawHits++;
    aci = aciUpdate(aci, served < LEVEL_MEDIUM ? 1 : 0);
  }
  const rep = aciReport(aci);
  console.log(`\n## Risk ACI (label-conditional, drifting truth, ${events} resolved events)\n`);
  console.log(table(["method", "events flagged medium+", "alpha_t"], [["ACI", f4(rep.longRunCoverage ?? 0), f4(rep.alphaT)], ["uncorrected", f4(rawHits / Math.max(1, events)), "-"]]));
  gate("risk: ACI flags >= 89% of disruptions medium+", rep.longRunCoverage ?? 0, ">=", 0.89);
  gate("risk: uncorrected model misses (stress is real)", rawHits / Math.max(1, events), "<=", 0.85);
  gate("risk: ACI never lowers a served risk", lowered, "==", 0);

  // 5. Parsers on the fixtures.
  const fx = (n: string) => JSON.parse(readFileSync(join(here, "../test/fixtures/risk", n), "utf8")) as unknown;
  const parsed = {
    chiba: parseJmaWarnings("120000", fx("jma-warning-120000.json"))?.warnings.length ?? -1,
    niigata: parseJmaWarnings("150000", fx("jma-warning-150000-snowstorm.json"))?.warnings.length ?? -1,
    tokyo: parseJmaWarnings("130000", fx("jma-warning-130000-none.json"))?.warnings.length ?? -1,
    quakes: parseP2PQuakes(fx("p2pquake-history.json")).length,
  };
  gate("risk: parser fixtures", [parsed.chiba === 1, parsed.niigata === 4, parsed.tokyo === 0, parsed.quakes === 2].every(Boolean) ? 1 : 0, "==", 1);
  return { fit, golden: golden.map(({ name, p, ok }) => ({ name, p, ok })), aci: { ...rep, uncorrected: rawHits / Math.max(1, events), events }, parsed };
}
