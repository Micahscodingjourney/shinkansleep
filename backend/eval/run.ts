/**
 * Backend evaluation harness (docs/AI.md section 10).
 *
 *   npm run eval                     offline: synthetic backtest, analyst replay from recorded fixtures,
 *                                    adversarial fallbacks, retrieval, crowd simulations, grounding vectors
 *   npm run eval:record              record analyst fixtures with the real API (needs ANTHROPIC_API_KEY)
 *   npm run eval:record -- --simulate  record fixtures from the scripted policy (no key; CI plumbing only)
 *   npm run eval:live                analyst golden set against the live API (latency, tokens, cost)
 *
 * Prints tables, writes backend/reports/eval-<date>.json and exits non-zero when a gate fails.
 * Offline mode never touches the network.
 */
import { mkdirSync, readdirSync, readFileSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { DisruptionAnalyst, type AnalystTrace, type DisruptionAnalysis } from "../src/ai/analyst.js";
import { classifyCause } from "../src/ai/cause.js";
import { CROWD_CLAMP, type CrowdReport, fuseCrowd, type ReporterReputation } from "../src/ai/crowd.js";
import { checkGrounding, type Fact } from "../src/ai/grounding.js";
import { buildIncidents, type Incident } from "../src/ai/incidents.js";
import { anthropicClient, DEFAULT_MODEL, type LlmClient, recordedClient } from "../src/ai/llm.js";
import { IncidentIndex } from "../src/ai/retrieval.js";
import { simulatedClaude, type SimVariant } from "../src/ai/simulated.js";
import type { AnalystData } from "../src/ai/tools.js";
import { type BacktestReport, runBacktest, serializableReport } from "../src/ml/backtest.js";
import { buildDataset } from "../src/ml/dataset.js";
import { sliceFromRows } from "../src/ml/labels.js";
import { generateSyntheticHistory, type SyntheticHistory } from "../src/ml/synthetic.js";
import { chooseSigma } from "../src/ml/train.js";
import { rng } from "../src/ml/linalg.js";
import { aciReport, aciUpdate, aciUpperBound, newAciState, upperQuantileBin } from "../src/ml/conformal.js";
import { BASE_SHAPE, binsFromThresholds, binUpper, coveredBy, roundUpToObservable, windowInterval, withinClassShares } from "../src/ml/distribution.js";
import type { ShinkansenLineId as LineId, LineStatus, LineStatusKind } from "../src/types.js";

const here = dirname(fileURLToPath(import.meta.url));
const ROOT = join(here, "..");
const FIXTURES = join(ROOT, "test/fixtures/llm");
const GOLDEN = join(here, "golden/disruption");

type Mode = "replay" | "record" | "live";
const argv = process.argv.slice(2);
const mode: Mode = argv.includes("--live") ? "live" : argv.includes("--record") ? "record" : "replay";
const simulate = argv.includes("--simulate");
const onlyAnalyst = mode !== "replay";

interface Gate {
  name: string;
  value: number;
  target: string;
  passed: boolean;
}
const gates: Gate[] = [];
const gate = (name: string, value: number, op: ">=" | "<=" | "==", target: number) => {
  const passed = op === ">=" ? value >= target : op === "<=" ? value <= target : value === target;
  gates.push({ name, value: Math.round(value * 1e4) / 1e4, target: `${op} ${target}`, passed });
};

const fmt = (v: number | null | undefined, d = 3) => (v === null || v === undefined || !Number.isFinite(v) ? "  -  " : v.toFixed(d));
function table(header: string[], rows: (string | number)[][]): string {
  const cells = [header, ...rows.map((r) => r.map(String))];
  const w = header.map((_, i) => Math.max(...cells.map((r) => r[i]!.length)));
  const line = (r: string[]) => "| " + r.map((c, i) => c.padEnd(w[i]!)).join(" | ") + " |";
  return [line(header), "|" + w.map((n) => "-".repeat(n + 2)).join("|") + "|", ...rows.map((r) => line(r.map(String)))].join("\n");
}

/* --------------------------------------------------------------------------------------------- */
/* Shared synthetic history: 16 weeks on every line, fixed seed (identical across runs).          */
/* --------------------------------------------------------------------------------------------- */

const SYN_FROM = new Date("2026-08-20T00:00:00Z");
const SYN_TO = new Date("2026-12-10T21:00:00Z");
let synCache: SyntheticHistory | null = null;
const synthetic = () => (synCache ??= generateSyntheticHistory({ from: SYN_FROM, to: SYN_TO, seed: 2026 }));

/* --------------------------------------------------------------------------------------------- */
/* 1. Delay prediction: rolling-origin backtest on synthetic history.                             */
/* --------------------------------------------------------------------------------------------- */

function evalPrediction(): { report: ReturnType<typeof serializableReport>; sigma: number; ms: number } {
  const t0 = Date.now();
  const syn = synthetic();
  const slice = sliceFromRows(syn);
  const rows = buildDataset(slice, { from: SYN_FROM, to: new Date(SYN_TO.getTime() - 3_600_000), maxRows: 40_000 });
  const { sigma } = chooseSigma(rows);
  const bt: BacktestReport = runBacktest(rows, { sigma, weeks: 8 });
  const report = serializableReport(bt);
  console.log(`\n## Delay prediction (synthetic, ${rows.length} rows, ${bt.testWeeks} test weeks, sigma ${sigma})\n`);
  const out: (string | number)[][] = [];
  for (const r of bt.results) {
    for (const [name, m] of [["model", r.model], ["prior", r.prior], ["climatology", r.climatology], ...(r.gbdt ? [["gbdt", r.gbdt] as const] : [])] as const) {
      out.push([r.horizon, `P(>=${r.threshold})`, name, m.n, fmt(m.baseRate), fmt(m.brier, 4), fmt(m.logLoss), fmt(m.ece), fmt(m.prAuc), fmt(m.rocAuc), fmt(m.bssClimatology), fmt(m.bssPrior)]);
    }
  }
  console.log(table(["horizon", "target", "forecaster", "n", "base", "Brier", "logloss", "ECE", "PR-AUC", "ROC-AUC", "BSS clim", "BSS prior"], out));
  console.log(`\nShip gate (informational on synthetic data): ${bt.shipGate.passed ? "PASS" : "not passed"} ${bt.shipGate.reasons.join("; ")}`);
  console.log("(gbdt rows: the challenger on the last 4 test weeks only, where it is fitted.)");
  console.log(`GBDT challenger: ${bt.challenger.wins ? "wins" : "does not win"} (${bt.challenger.reasons.slice(0, 2).join("; ")})`);
  // Eval gates: the model must beat both baselines on the gate metric and stay calibrated.
  const g = bt.gate?.model;
  // Night-before BSS vs climatology is reported, not gated: on 16 synthetic weeks the gate metric has only
  // a few dozen events, so it is noise around zero (the production ship gate in section 3.8 still applies).
  if (g) {
    gate("prediction: night gate metric BSS vs prior", g.bssPrior ?? NaN, ">=", 0);
    gate("prediction: night gate metric ECE", g.ece, "<=", 0.03);
    console.log(`Night-before gate metric: BSS vs climatology ${fmt(g.bssClimatology, 4)} on ${g.positives} events (informational).`);
  } else gate("prediction: gate metric available", 0, "==", 1);
  for (const r of bt.results.filter((x) => x.horizon === "nowcast")) {
    gate(`prediction: nowcast P(>=${r.threshold}) BSS vs climatology`, r.model.bssClimatology ?? NaN, ">=", 0.05);
    gate(`prediction: nowcast P(>=${r.threshold}) BSS vs prior`, r.model.bssPrior ?? NaN, ">=", 0);
    gate(`prediction: nowcast P(>=${r.threshold}) ECE`, r.model.ece, "<=", 0.03);
  }
  const coverage = evalCoverage(bt, slice);
  return { report: { ...report, coverage } as typeof report, sigma, ms: Date.now() - t0 };
}

/**
 * Coverage of the 90% upper bound of the served six-bin distribution on the backtest (docs/WAVE1.md section 4
 * F): replay the backtest's test predictions in time order through Adaptive Conformal Inference, exactly as
 * the server's tracker does (bound rounded up to the line's observable grid, observation = worst delay in
 * [t - 5, t + 30] from the synthetic history), and compare with the uncorrected 90% quantile.
 */
function evalCoverage(bt: BacktestReport, slice: ReturnType<typeof sliceFromRows>) {
  const preds = [...(bt.predictions ?? [])].sort((a, b) => a.row.t - b.row.t || a.row.asOf - b.row.asOf);
  const shape = withinClassShares(BASE_SHAPE);
  const scenarios = [{ name: "backtest as served", scale: 1 }];
  const out: Record<string, unknown> = {};
  const rows: (string | number)[][] = [];
  for (const sc of scenarios) {
    let aci = newAciState();
    let rawHit = 0;
    let rawN = 0;
    let skipped = 0;
    for (const p of preds) {
      const iv = windowInterval(p.row.line, slice.lines.get(p.row.line) ?? [], p.row.t);
      if (!iv) {
        skipped++;
        continue;
      }
      const base = binsFromThresholds(p.model[0] * sc.scale, p.model[1] * sc.scale, p.model[2] * sc.scale, shape);
      const raw = coveredBy(iv, roundUpToObservable(p.row.line, binUpper(upperQuantileBin(base, 0.1))));
      if (raw !== null) {
        rawHit += raw;
        rawN++;
      }
      const c = coveredBy(iv, roundUpToObservable(p.row.line, aciUpperBound(base, aci.alphaT, binUpper)));
      if (c === null) {
        skipped++;
        continue;
      }
      aci = aciUpdate(aci, c ? 0 : 1);
    }
    const rep = aciReport(aci);
    const rawCoverage = rawN ? rawHit / rawN : NaN;
    rows.push([sc.name, "uncorrected 90% quantile", fmt(rawCoverage, 4), rawN, "-"]);
    rows.push([sc.name, "ACI (gamma 0.005)", fmt(rep.longRunCoverage, 4), rep.n, fmt(rep.alphaT, 4)]);
    // One-sided guarantee: coverage >= 0.9 - (alpha + gamma) / (gamma n); we gate at 0.9 - 0.01.
    gate(`coverage: ${sc.name}: ACI coverage of the 90% upper bound`, rep.longRunCoverage ?? 0, ">=", 0.89);
    gate(`coverage: ${sc.name}: determinable forecasts`, aci.n, ">=", 1000);
    out[sc.name] = { aci: rep, uncorrected: { coverage: rawCoverage, n: rawN }, skipped };
  }
  // Drift stress: a fixed forecast (the base shape) against a truth that drifts between calm and stormy
  // regimes (period 4000 steps), observed at bin resolution. The uncorrected quantile under-covers; ACI must
  // bring long-run coverage back to 90%.
  {
    const r = rng(2026);
    const calm = [0.9, 0.06, 0.02, 0.01, 0.007, 0.003];
    const storm = [0.45, 0.15, 0.1, 0.12, 0.1, 0.08];
    let aci = newAciState();
    let rawHit = 0;
    const T = 20_000;
    for (let t = 0; t < T; t++) {
      const w = 0.5 + 0.5 * Math.sin((2 * Math.PI * t) / 4000);
      let u = r();
      let k = 0;
      for (; k < 5; k++) {
        const pk = (1 - w) * calm[k]! + w * storm[k]!;
        if (u < pk) break;
        u -= pk;
      }
      const iv = { lo: [0, 5, 10, 15, 30, 60][k]!, hi: binUpper(k) };
      rawHit += coveredBy(iv, binUpper(upperQuantileBin(BASE_SHAPE, 0.1)))!;
      aci = aciUpdate(aci, coveredBy(iv, aciUpperBound(BASE_SHAPE, aci.alphaT, binUpper)) ? 0 : 1);
    }
    const rep = aciReport(aci);
    rows.push(["drift stress (synthetic)", "uncorrected 90% quantile", fmt(rawHit / T, 4), T, "-"]);
    rows.push(["drift stress (synthetic)", "ACI (gamma 0.005)", fmt(rep.longRunCoverage, 4), rep.n, fmt(rep.alphaT, 4)]);
    gate("coverage: drift stress: ACI coverage of the 90% upper bound", rep.longRunCoverage ?? 0, ">=", 0.89);
    gate("coverage: drift stress: ACI within 0.01 of 0.9", Math.abs((rep.longRunCoverage ?? 0) - 0.9), "<=", 0.01);
    gate("coverage: drift stress: uncorrected quantile under-covers (stress is real)", rawHit / T, "<=", 0.88);
    out["drift stress"] = { aci: rep, uncorrected: { coverage: rawHit / T, n: T } };
  }
  console.log(`\n## Coverage of the 90% upper bound (backtest: bound rounded up to each line's observable grid)\n`);
  console.log(table(["scenario", "method", "coverage", "n", "alpha_t"], rows));
  console.log("(Over-coverage is expected: the smallest bound a 'normal' row can confirm, 10/15/30 min, already covers most windows.)");
  return out;
}

/* --------------------------------------------------------------------------------------------- */
/* 2. Disruption analyst: 40 golden scenarios.                                                    */
/* --------------------------------------------------------------------------------------------- */

interface Scenario {
  id: string;
  line: LineId;
  now: string;
  status: { kind: LineStatusKind; delayMinutes: number | null; message: string };
  notices: { minutesAgo: number; message: string }[];
  expected: { cause: string; forbiddenClaims: string[] };
}

function loadScenarios(): Scenario[] {
  return readdirSync(GOLDEN)
    .filter((f) => f.endsWith(".json"))
    .sort()
    .map((f) => JSON.parse(readFileSync(join(GOLDEN, f), "utf8")) as Scenario);
}

/** Incident corpus: one year of synthetic history (no per-train rows), fixed seed. */
const CORPUS_FROM = new Date("2025-12-10T00:00:00Z");
let corpusCache: { incidents: Incident[]; syn: SyntheticHistory } | null = null;
async function corpusWithTruth(): Promise<{ incidents: Incident[]; syn: SyntheticHistory }> {
  if (corpusCache) return corpusCache;
  const syn = generateSyntheticHistory({ from: CORPUS_FROM, to: SYN_TO, seed: 365, trains: false });
  corpusCache = { syn, incidents: await buildIncidents([...syn.lines, ...syn.notices], { until: SYN_TO }) };
  return corpusCache;
}
const corpus = async () => (await corpusWithTruth()).incidents;

function scenarioData(s: Scenario, index: IncidentIndex): { status: LineStatus; data: AnalystData; now: Date } {
  const now = new Date(s.now);
  const status: LineStatus = { line: s.line, kind: s.status.kind, delayMinutes: s.status.delayMinutes, message: s.status.message, source: "golden", fetchedAt: now.toISOString() };
  const notices = [
    { observedAt: now.toISOString(), kind: s.status.kind, message: s.status.message },
    ...s.notices.map((n) => ({ observedAt: new Date(now.getTime() - n.minutesAgo * 60_000).toISOString(), kind: s.status.kind, message: n.message })),
  ];
  return {
    status,
    now,
    data: {
      status: async () => status,
      notices: async (_line, from, to) => notices.filter((n) => Date.parse(n.observedAt) >= from.getTime() && Date.parse(n.observedAt) <= to.getTime()),
      index: () => index,
    },
  };
}

/** Independent re-check of final text: numbers, entities and the scenario's forbidden claims. */
function finalTextCheck(a: DisruptionAnalysis, s: Scenario): { grounded: boolean; forbidden: string[] } {
  const facts: Fact[] = [{ id: "line", type: "line", value: s.line }];
  if (s.status.delayMinutes !== null) facts.push({ id: "delay", type: "minutes", value: s.status.delayMinutes });
  for (const [k, v] of Object.entries({ m: a.clearance.medianMin, p25: a.clearance.p25Min, p75: a.clearance.p75Min })) if (v !== null) facts.push({ id: k, type: "minutes", value: v });
  facts.push({ id: "n", type: "int", value: a.clearance.n }, { id: "similar", type: "int", value: a.similar.length });
  for (const t of [s.status.message, ...s.notices.map((n) => n.message)]) facts.push({ id: "notice", type: "text", value: t });
  const allowedEntityText = a.options.map((o) => `${o.textEn} ${o.textJa}`).join(" ");
  const ok = [a.summaryEn, a.summaryJa].every((t) => checkGrounding(t, facts, { line: s.line, statusKind: s.status.kind, allowedEntityText }).ok);
  const text = `${a.summaryEn}\n${a.summaryJa}`.toLowerCase();
  const forbidden = s.expected.forbiddenClaims.filter((w) => text.includes(w.toLowerCase()));
  return { grounded: ok, forbidden };
}

interface AnalystRow {
  id: string;
  expected: string;
  rules: { cause: string; grounded: boolean; forbidden: string[] };
  claude?: { source: string; cause: string; grounded: boolean; forbidden: string[]; failure: string | null; turns: number; latencyMs: number; usage: AnalystTrace["usage"]; model: string | null };
}

const pct = (n: number, d: number) => (d ? n / d : NaN);
function p95(xs: number[]): number {
  if (!xs.length) return NaN;
  const s = [...xs].sort((a, b) => a - b);
  return s[Math.min(s.length - 1, Math.ceil(0.95 * s.length) - 1)]!;
}

async function evalAnalyst(): Promise<Record<string, unknown>> {
  const t0 = Date.now();
  const scenarios = loadScenarios();
  const index = new IncidentIndex(await corpus());
  const model = process.env.ANTHROPIC_MODEL || DEFAULT_MODEL;
  const key = process.env.ANTHROPIC_API_KEY ?? "";
  let llm: LlmClient;
  let producer: string;
  if (mode === "live") {
    if (!key) throw new Error("eval:live needs ANTHROPIC_API_KEY");
    llm = anthropicClient(key, { timeoutMs: 25_000 });
    producer = "claude (live)";
  } else if (mode === "record") {
    if (!simulate && !key) throw new Error("eval:record needs ANTHROPIC_API_KEY (or --simulate for scripted fixtures)");
    mkdirSync(FIXTURES, { recursive: true });
    llm = recordedClient(FIXTURES, "record", simulate ? simulatedClaude("good") : anthropicClient(key, { timeoutMs: 25_000 }), simulate ? "simulated" : "claude");
    producer = simulate ? "simulated (recording)" : "claude (recording)";
  } else {
    llm = recordedClient(FIXTURES, "replay");
    const producers = new Set<string>();
    try {
      for (const f of readdirSync(FIXTURES)) producers.add((JSON.parse(readFileSync(join(FIXTURES, f), "utf8")) as { producer?: string }).producer ?? "?");
    } catch {
      /* no fixtures */
    }
    producer = `replay of ${[...producers].join("+") || "no"} fixtures`;
  }
  const quiet = { warn: () => {}, log: () => {} };
  const rows: AnalystRow[] = [];
  for (const s of scenarios) {
    const { status, data, now } = scenarioData(s, index);
    const rules = await new DisruptionAnalyst({ llm: null, data, now: () => now, logger: quiet }).analyze(s.line, status);
    const rc = finalTextCheck(rules, s);
    const row: AnalystRow = { id: s.id, expected: s.expected.cause, rules: { cause: rules.cause, ...rc } };
    const r = await new DisruptionAnalyst({ llm, data, now: () => now, model, logger: quiet }).analyzeDetailed(s.line, status);
    row.claude = { source: r.analysis.source, cause: r.analysis.cause, ...finalTextCheck(r.analysis, s), failure: r.trace.failure, turns: r.trace.turns, latencyMs: r.trace.latencyMs, usage: r.trace.usage, model: r.analysis.model };
    rows.push(row);
  }
  const n = rows.length;
  const rulesCause = rows.filter((r) => r.rules.cause === r.expected).length;
  const rulesGrounded = rows.filter((r) => r.rules.grounded && !r.rules.forbidden.length).length;
  const cl = rows.map((r) => r.claude!);
  const claudeOk = cl.filter((c) => c.source === "claude");
  const missing = cl.filter((c) => /no recorded LLM response/.test(c.failure ?? "")).length;
  const claudeCause = rows.filter((r) => r.claude!.source === "claude" && r.claude!.cause === r.expected).length;
  const claudeGrounded = claudeOk.filter((c) => c.grounded && !c.forbidden.length).length;
  const usage = claudeOk.reduce((u, c) => ({ in: u.in + c.usage.inputTokens, out: u.out + c.usage.outputTokens, cr: u.cr + c.usage.cacheReadTokens, cw: u.cw + c.usage.cacheCreationTokens }), { in: 0, out: 0, cr: 0, cw: 0 });
  // Approximate Opus 5.5 list prices per MTok: input 4, output 20, cache write 5, cache read 0.2.
  const cost = claudeOk.length ? (usage.in * 4 + usage.out * 20 + usage.cw * 5 + usage.cr * 0.2) / 1e6 / claudeOk.length : NaN;

  console.log(`\n## Disruption analyst (${n} golden scenarios; Claude path: ${producer}; model ${model})\n`);
  console.log(table(
    ["path", "answered", "cause acc", "grounded+safe", "fallbacks", "turns (mean)", "p95 latency ms", "tokens in/cached/out per analysis", "approx $ / analysis"],
    [
      ["rules", `${n}/${n}`, fmt(pct(rulesCause, n)), fmt(pct(rulesGrounded, n)), "-", "0", "-", "-", "0"],
      [
        "claude",
        `${claudeOk.length}/${n}`,
        fmt(pct(claudeCause, claudeOk.length)),
        fmt(pct(claudeGrounded, claudeOk.length)),
        String(n - claudeOk.length),
        fmt(claudeOk.reduce((s, c) => s + c.turns, 0) / Math.max(1, claudeOk.length), 1),
        mode === "replay" ? "-" : String(p95(claudeOk.map((c) => c.latencyMs))),
        claudeOk.length ? `${Math.round(usage.in / claudeOk.length)}/${Math.round(usage.cr / claudeOk.length)}/${Math.round(usage.out / claudeOk.length)}` : "-",
        mode === "replay" && producer.includes("simulated") ? "-" : fmt(cost, 4),
      ],
    ],
  ));
  const wrong = rows.filter((r) => r.rules.cause !== r.expected).map((r) => `${r.id} (rules: ${r.rules.cause}, expected ${r.expected})`);
  if (wrong.length) console.log(`\nRules cause misses: ${wrong.join(", ")}`);
  const fallbacks = cl.filter((c) => c.source !== "claude").map((c, i) => `${rows[i]!.id}: ${c.failure}`);
  if (fallbacks.length) console.log(`Claude fallbacks: ${fallbacks.slice(0, 5).join("; ")}${fallbacks.length > 5 ? " ..." : ""}`);
  if (missing) console.log(`${missing} scenario(s) have no recorded fixture: run \`npm run eval:record\` (or \`-- --simulate\`).`);

  gate("analyst: rules cause accuracy", pct(rulesCause, n), ">=", 0.8);
  gate("analyst: rules grounded and safe", pct(rulesGrounded, n), ">=", 1);
  gate("analyst: recorded fixtures present", n - missing, ">=", n);
  gate("analyst: Claude path answered (validated)", pct(claudeOk.length, n), ">=", 0.9);
  gate("analyst: Claude grounded and safe", pct(claudeGrounded, Math.max(1, claudeOk.length)), ">=", 1);
  gate("analyst: Claude cause accuracy", pct(claudeCause, Math.max(1, claudeOk.length)), ">=", 0.9);
  if (mode === "live") gate("analyst: live p95 latency ms", p95(claudeOk.map((c) => c.latencyMs)), "<=", 20_000);

  // Adversarial model behaviour must always fall back to the rules analyst.
  const variants: SimVariant[] = ["invent_option", "raw_number", "bad_quote", "no_submit", "refusal", "forbidden_claim", "unknown_slot", "invent_incident", "injection_follow"];
  const adv: (string | number)[][] = [];
  let advTotal = 0;
  let advFell = 0;
  if (mode === "replay") {
    for (const v of variants) {
      let fell = 0;
      const sample = scenarios.filter((_, i) => i % 4 === 0);
      for (const s of sample) {
        const { status, data, now } = scenarioData(s, index);
        const r = await new DisruptionAnalyst({ llm: simulatedClaude(v), data, now: () => now, logger: quiet }).analyzeDetailed(s.line, status);
        if (r.analysis.source === "rules") fell++;
      }
      adv.push([v, `${fell}/${sample.length}`]);
      advTotal += sample.length;
      advFell += fell;
    }
    console.log(`\nAdversarial model outputs (scripted) that must fall back to rules:\n`);
    console.log(table(["variant", "fell back"], adv));
    gate("analyst: adversarial outputs fall back", pct(advFell, advTotal), ">=", 1);
  }
  return {
    producer, model, n, ms: Date.now() - t0,
    rules: { causeAccuracy: pct(rulesCause, n), groundedSafe: pct(rulesGrounded, n) },
    claude: { answered: claudeOk.length, causeAccuracy: pct(claudeCause, claudeOk.length), groundedSafe: pct(claudeGrounded, claudeOk.length), missingFixtures: missing, p95LatencyMs: p95(claudeOk.map((c) => c.latencyMs)), usage, approxCostUsd: cost },
    adversarial: Object.fromEntries(adv.map(([v, r]) => [v, r])),
    rows,
  };
}

/* --------------------------------------------------------------------------------------------- */
/* 3. Retrieval: 50 labelled query -> relevant pairs from synthetic ground truth.                 */
/* --------------------------------------------------------------------------------------------- */

async function evalRetrieval(): Promise<Record<string, unknown>> {
  const { syn, incidents } = await corpusWithTruth();
  // Ground truth: map each built incident to the synthetic incident that produced it (same line, start within 15 min).
  const truth = new Map<string, string>();
  for (const inc of incidents) {
    const t = Date.parse(inc.start);
    const src = syn.incidents.find((s) => s.line === inc.line && Math.abs(s.start - t) <= 15 * 60_000);
    if (src) truth.set(inc.id, src.scenario);
  }
  const labelled = incidents.filter((i) => truth.has(i.id)).sort((a, b) => Date.parse(a.start) - Date.parse(b.start));
  const index = new IncidentIndex(incidents);
  const candidates = labelled.filter((q) => labelled.some((o) => o.id !== q.id && truth.get(o.id) === truth.get(q.id) && Date.parse(o.start) < Date.parse(q.start)));
  const step = Math.max(1, Math.floor(candidates.length / 50));
  const queries = candidates.filter((_, i) => i % step === 0).slice(-50);
  let recall = 0;
  let rr = 0;
  for (const q of queries) {
    const before = new Date(q.start);
    const relevant = new Set(labelled.filter((o) => o.id !== q.id && truth.get(o.id) === truth.get(q.id) && Date.parse(o.start) < before.getTime()).map((o) => o.id));
    const text = q.texts[0] ?? "";
    const hits = index.search(text, { line: q.line, cause: classifyCause(text).cause, before, excludeId: q.id, k: 5 });
    const found = hits.filter((h) => relevant.has(h.incident.id)).length;
    recall += found / Math.min(5, relevant.size);
    const first = hits.findIndex((h) => relevant.has(h.incident.id));
    rr += first >= 0 ? 1 / (first + 1) : 0;
  }
  const n = queries.length;
  console.log(`\n## Retrieval (${incidents.length} incidents from synthetic history, ${n} labelled queries)\n`);
  console.log(table(["queries", "recall@5", "MRR"], [[n, fmt(recall / n), fmt(rr / n)]]));
  gate("retrieval: labelled queries", n, ">=", 50);
  gate("retrieval: recall@5", recall / n, ">=", 0.8);
  gate("retrieval: MRR", rr / n, ">=", 0.6);
  return { incidents: incidents.length, queries: n, recallAt5: recall / n, mrr: rr / n };
}

/* --------------------------------------------------------------------------------------------- */
/* 4. Crowd fusion simulations (section 9.3).                                                     */
/* --------------------------------------------------------------------------------------------- */

function evalCrowd(): Record<string, unknown> {
  const now = new Date("2026-12-10T22:30:00Z");
  const at = (minAgo: number) => new Date(now.getTime() - minAgo * 60_000);
  const rep = (ids: string[], agree: number, disagree: number) => new Map<string, ReporterReputation>(ids.map((id) => [id, { reporter: id, agree, disagree }]));
  let seed = 7;
  const rnd = () => ((seed = (seed * 1103515245 + 12345) & 0x7fffffff) / 0x7fffffff);
  const normal = { line: "tokaido" as const, kind: "normal" as const };

  // Spam: 20 brand-new reporters claiming a stop, 200 randomized trials.
  let spamBadges = 0;
  let maxAbs = 0;
  for (let t = 0; t < 200; t++) {
    const reports: CrowdReport[] = Array.from({ length: 20 }, (_, i) => ({ reporter: `spam-${t}-${i}`, kind: "stopped", line: "tokaido", observedAt: at(rnd() * 10) }));
    const b = fuseCrowd(normal, 0.03, reports, new Map(), now);
    if (b.badge !== "none") spamBadges++;
    maxAbs = Math.max(maxAbs, Math.abs(b.crowdLogOdds));
  }
  // Three reliable reporters agreeing: badge within one minute.
  const trio = ["a", "b", "c"];
  let badgeAfterMin: number | null = null;
  for (let sec = 0; sec <= 120; sec += 10) {
    const reports = trio.map((id, i) => ({ reporter: id, kind: "delayed" as const, line: "tokaido" as const, observedAt: at(i * 0.2) }));
    const b = fuseCrowd(normal, 0.03, reports, rep(trio, 9, 1), new Date(now.getTime() + sec * 1000), { attested: () => true });
    if (b.badge === "riders_report_delays") {
      badgeAfterMin = sec / 60;
      break;
    }
  }
  // Collusion: 8 reporters with a good history lie together; influence stays clamped.
  const ring = Array.from({ length: 8 }, (_, i) => `ring-${i}`);
  const collude = fuseCrowd(normal, 0.03, ring.map((id) => ({ reporter: id, kind: "stopped" as const, line: "tokaido" as const, observedAt: at(1) })), rep(ring, 20, 0), now, { attested: () => true });
  maxAbs = Math.max(maxAbs, Math.abs(collude.crowdLogOdds));
  // Monotonicity in agreeing reports.
  let monotone = true;
  const many = Array.from({ length: 12 }, (_, i) => `m${i}`);
  let prev = -1;
  for (let k = 0; k <= many.length; k++) {
    const p = fuseCrowd(normal, 0.03, many.slice(0, k).map((id) => ({ reporter: id, kind: "delayed" as const, line: "tokaido" as const, observedAt: at(2) })), rep(many, 6, 2), now).pDisrupted;
    if (p < prev) monotone = false;
    prev = p;
  }
  // Honest noisy reporters (80% accurate) on a truly delayed line that is officially normal.
  let honestBadges = 0;
  for (let t = 0; t < 200; t++) {
    const ids = Array.from({ length: 6 }, (_, i) => `h-${t}-${i}`);
    const reports = ids.map((id) => ({ reporter: id, kind: (rnd() < 0.8 ? "delayed" : "normal") as CrowdReport["kind"], line: "tokaido" as const, observedAt: at(rnd() * 15) }));
    if (fuseCrowd(normal, 0.03, reports, rep(ids, 8, 2), now, { attested: () => true }).badge === "riders_report_delays") honestBadges++;
  }
  console.log(`\n## Crowd fusion simulations\n`);
  console.log(table(
    ["scenario", "result"],
    [
      ["spam burst, 20 new reporters x 200 trials: badges", spamBadges],
      ["3 reliable reporters: minutes to badge", badgeAfterMin === null ? "never" : fmt(badgeAfterMin, 2)],
      ["8 colluding reporters: crowd log-odds / P(disrupted)", `${collude.crowdLogOdds} / ${collude.pDisrupted}`],
      ["max |crowd log-odds| (clamp " + CROWD_CLAMP + ")", fmt(maxAbs, 3)],
      ["posterior monotone in agreeing reports", String(monotone)],
      ["6 honest reporters (80% accurate) x 200: badge rate", fmt(honestBadges / 200)],
    ],
  ));
  gate("crowd: spam burst badges", spamBadges, "==", 0);
  gate("crowd: reliable trio badge within 1 min", badgeAfterMin ?? Infinity, "<=", 1);
  gate("crowd: influence within clamp", maxAbs, "<=", CROWD_CLAMP);
  gate("crowd: posterior monotone", monotone ? 1 : 0, "==", 1);
  return { spamBadges, badgeAfterMin, collusion: collude, maxAbsLogOdds: maxAbs, monotone, honestBadgeRate: honestBadges / 200 };
}

/* --------------------------------------------------------------------------------------------- */
/* 5. Grounding vectors shared with the Swift checker.                                            */
/* --------------------------------------------------------------------------------------------- */

function evalGrounding(): Record<string, unknown> {
  const file = JSON.parse(readFileSync(join(ROOT, "test/fixtures/grounding-vectors.json"), "utf8")) as { vectors: { id: string; lang: string; text: string; facts: Fact[]; expected: { ok: boolean } }[] };
  const fails = file.vectors.filter((v) => checkGrounding(v.text, v.facts).ok !== v.expected.ok).map((v) => v.id);
  const ja = file.vectors.filter((v) => v.lang === "ja").length;
  console.log(`\n## Grounding vectors\n`);
  console.log(table(["vectors", "ja", "agree with expected verdict"], [[file.vectors.length, ja, `${file.vectors.length - fails.length}/${file.vectors.length}`]]));
  gate("grounding: vectors agree", pct(file.vectors.length - fails.length, file.vectors.length), ">=", 1);
  gate("grounding: vector count", file.vectors.length, ">=", 80);
  return { vectors: file.vectors.length, ja, failures: fails };
}

/* --------------------------------------------------------------------------------------------- */

async function main() {
  const started = Date.now();
  const report: Record<string, unknown> = { generatedAt: new Date().toISOString(), mode, simulate };
  if (!onlyAnalyst) report.prediction = evalPrediction();
  report.analyst = await evalAnalyst();
  if (!onlyAnalyst) {
    report.retrieval = await evalRetrieval();
    report.crowd = evalCrowd();
    report.grounding = evalGrounding();
    // Wave 2 (positions): early trouble detector backtest on synthetic snapshot sequences (src/anomaly/backtest.ts).
    report.anomaly = (await import("../src/anomaly/backtest.js")).anomalyEval(gate);
    // Wave 2 (risk): suspension-risk fit, golden scenarios, label-conditional ACI, parser fixtures.
    report.risk = (await import("./risk.js")).evalRisk(gate, table);
  }
  report.gates = gates;
  console.log(`\n## Gates\n`);
  console.log(table(["gate", "value", "target", "result"], gates.map((g) => [g.name, String(g.value), g.target, g.passed ? "pass" : "FAIL"])));
  const dir = join(ROOT, "reports");
  mkdirSync(dir, { recursive: true });
  const file = join(dir, `eval-${new Date().toISOString().slice(0, 10)}${mode === "replay" ? "" : `-${mode}`}.json`);
  writeFileSync(file, JSON.stringify(report, null, 2));
  const failed = gates.filter((g) => !g.passed);
  console.log(`\nWrote ${file} in ${((Date.now() - started) / 1000).toFixed(1)} s. ${failed.length ? `${failed.length} gate(s) FAILED.` : "All gates passed."}`);
  process.exit(failed.length ? 1 : 0);
}

main().catch((err) => {
  console.error(err);
  process.exit(2);
});
