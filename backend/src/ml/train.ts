import { createHash } from "node:crypto";
import type { ShinkansenLineId as LineId } from "../types.js";
import { type ModelArtifact, type ModelArtifactStore, predictWithArtifact } from "./artifact.js";
import {
  type BacktestReport, challengerEligible, fitGbdtWithCalibration, fitOrdinalWithCalibration, meanBrier, runBacktest,
  serializableReport, SHIP, WEEK_MS,
} from "./backtest.js";
import { buildDataset, type DatasetRow, N_LINES } from "./dataset.js";
import { FEATURE_NAMES, FEATURE_VERSION, N_FEATURES } from "./features.js";
import type { GbdtOptions } from "./gbdt.js";
import { exceeds, loadSlice } from "./labels.js";
import { fitOrdinal, linearPredictor, thresholds, type OrdinalParams, type OrdinalRow, rowLogLik } from "./ordinal.js";
import { ordinalPrior } from "./prior.js";
import { DAY_MS, HOUR_MS } from "./time.js";
import type { HistoryReader } from "./types.js";

export const SIGMA_GRID = [0.25, 0.5, 1, 2] as const;

/** Mean censored log-likelihood of rows under params (higher is better). */
export function meanLogLik(params: OrdinalParams, rows: readonly OrdinalRow[]): number {
  let s = 0;
  let n = 0;
  for (const r of rows) {
    const eta = linearPredictor(params.w, r.x);
    const t = thresholds(params, r.lineIdx);
    s += (r.weight ?? 1) * rowLogLik([eta - t[0], eta - t[1], eta - t[2]], r.label);
    n += r.weight ?? 1;
  }
  return n ? s / n : 0;
}

/**
 * Prior strength by time-ordered cross-validation: expanding window over `folds` forward chunks.
 * Never shuffles (a random split would leak weather/incident episodes across folds).
 */
export function chooseSigma(rows: readonly DatasetRow[], grid: readonly number[] = SIGMA_GRID, folds = 3): { sigma: number; scores: Record<string, number> } {
  const sorted = [...rows].sort((a, b) => a.t - b.t);
  const scores: Record<string, number> = {};
  if (sorted.length < 500) return { sigma: 0.5, scores };
  const chunk = Math.floor(sorted.length / (folds + 1));
  let best = { sigma: grid[0]!, score: -Infinity };
  // Warm start each fold from the previous sigma's solution on the same fold (Newton then needs 2-4 steps).
  const warm: (OrdinalParams | undefined)[] = [];
  for (const sigma of grid) {
    let total = 0;
    for (let f = 1; f <= folds; f++) {
      const train = sorted.slice(0, f * chunk);
      const valid = sorted.slice(f * chunk, (f + 1) * chunk);
      const fit = fitOrdinal(train, ordinalPrior(sigma), N_LINES, { maxIter: 25, init: warm[f] });
      warm[f] = fit.params;
      total += meanLogLik(fit.params, valid);
    }
    scores[String(sigma)] = Math.round((total / folds) * 1e6) / 1e6;
    if (total / folds > best.score) best = { sigma, score: total / folds };
  }
  return { sigma: best.sigma, scores };
}

export interface TrainOptions {
  now: Date;
  sigma?: number;
  /** Most recent test weeks for the promotion backtest (default 4). */
  backtestWeeks?: number;
  challenger?: GbdtOptions | false;
}

export interface TrainResult {
  artifact: ModelArtifact;
  backtest: BacktestReport;
  sigmaScores: Record<string, number>;
}

function versionOf(kind: string, now: Date, payload: unknown): string {
  const h = createHash("sha256").update(JSON.stringify(payload)).digest("hex").slice(0, 6);
  return `${kind}-${now.toISOString().slice(0, 10)}-${h}`;
}

const round = (v: number, d = 6) => Math.round(v * 10 ** d) / 10 ** d;

/**
 * Train the delay model: sigma by time-ordered CV, final fit on everything before the last week,
 * calibrators on the last week, rolling-origin backtest over the last weeks for the ship gate and the
 * GBDT challenger.
 */
export function trainDelayModel(rowsIn: readonly DatasetRow[], opts: TrainOptions): TrainResult {
  const rows = [...rowsIn].sort((a, b) => a.t - b.t);
  if (!rows.length) throw new Error("no training rows");
  const { sigma, scores } = opts.sigma !== undefined ? { sigma: opts.sigma, scores: {} } : chooseSigma(rows);
  const lastT = rows[rows.length - 1]!.t;
  let calStart = lastT - WEEK_MS;
  if (rows.filter((r) => r.t >= calStart).length > rows.length * 0.5 || rows.filter((r) => r.t < calStart).length < 100) {
    calStart = rows[Math.floor(rows.length * 0.8)]!.t;
  }
  const train = rows.filter((r) => r.t < calStart);
  const cal = rows.filter((r) => r.t >= calStart);
  const fit = fitOrdinalWithCalibration(train, cal, sigma);
  const backtest = runBacktest(rows, { sigma, weeks: opts.backtestWeeks ?? 4, challenger: opts.challenger });

  const means = new Float64Array(N_FEATURES);
  let wsum = 0;
  for (const r of train) {
    const w = r.weight ?? 1;
    for (let i = 0; i < N_FEATURES; i++) means[i]! += w * r.x[i]!;
    wsum += w;
  }
  for (let i = 0; i < N_FEATURES; i++) means[i] = wsum ? means[i]! / wsum : 0;

  let gbdt: ModelArtifact["gbdt"];
  let kind: ModelArtifact["kind"] = "ordinal";
  if (backtest.challenger.wins && opts.challenger !== false && challengerEligible(train)) {
    gbdt = fitGbdtWithCalibration(train, cal, opts.challenger ?? {});
    kind = "gbdt";
  }
  const w = Array.from(fit.params.w, (v) => round(v));
  const artifact: ModelArtifact = {
    version: versionOf(kind, opts.now, { w, a: fit.params.a, n: rows.length }),
    kind,
    featureVersion: FEATURE_VERSION,
    featureNames: [...FEATURE_NAMES],
    w,
    theta: fit.params.a.map((v) => round(v)),
    delta: Array.from(fit.params.d, (v) => round(v)),
    featureMeans: Array.from(means, (v) => round(v, 4)),
    calibrators: fit.calibrators,
    gbdt,
    sigma,
    nRows: rows.length,
    trainedFrom: new Date(rows[0]!.t).toISOString(),
    trainedThrough: new Date(lastT).toISOString(),
    createdAt: opts.now.toISOString(),
    metrics: { ...serializableReport(backtest), sigmaScores: scores },
    shipGate: backtest.shipGate,
  };
  return { artifact, backtest, sigmaScores: scores };
}

/** Regression guard: Brier of an artifact on rows (average over determined thresholds). */
export function artifactBrier(a: ModelArtifact, rows: readonly DatasetRow[]): number {
  return meanBrier(rows.map((row) => {
    const ps = predictWithArtifact(a, row.x, row.lineIdx, { interval: false });
    return { row, model: [ps[0]!.p, ps[1]!.p, ps[2]!.p] as [number, number, number] };
  }));
}

export interface RetrainDeps {
  history: HistoryReader;
  artifacts: ModelArtifactStore;
  now: () => Date;
  logger?: Pick<Console, "log" | "warn">;
}

export interface RetrainOptions {
  /** Days of history to train on (default 120). */
  days?: number;
  maxRows?: number;
  lines?: readonly LineId[];
  challenger?: GbdtOptions | false;
  sigma?: number;
}

export interface RetrainResult {
  status: "promoted" | "kept_previous" | "insufficient_data";
  version: string | null;
  previousVersion: string | null;
  rows: number;
  shipGate: ModelArtifact["shipGate"] | null;
  serving: "model" | "prior";
  regression: { newBrier: number; previousBrier: number | null; tolerance: number } | null;
  durationMs: number;
  backtest: Omit<BacktestReport, "predictions"> | null;
}

export const MIN_TRAIN_ROWS = 200;

/** Nightly retrain: build the dataset, train, apply the regression guard, store the artifact. */
export async function retrain(deps: RetrainDeps, opts: RetrainOptions = {}): Promise<RetrainResult> {
  const started = Date.now();
  const now = deps.now();
  const days = opts.days ?? 120;
  const from = new Date(now.getTime() - days * DAY_MS);
  const to = new Date(now.getTime() - HOUR_MS);
  // State features look back 7 days, labels look 30 min ahead.
  const slice = await loadSlice(deps.history, new Date(from.getTime() - 8 * DAY_MS), now);
  const rows = buildDataset(slice, { from, to, lines: opts.lines, maxRows: opts.maxRows ?? 60_000 });
  const previous = await deps.artifacts.get();
  const labelled = rows.filter((r) => exceeds(r.label, 1) !== null || r.label.lo === 3).length;
  if (rows.length < MIN_TRAIN_ROWS || labelled < MIN_TRAIN_ROWS) {
    return {
      status: "insufficient_data", version: null, previousVersion: previous?.version ?? null, rows: rows.length, shipGate: null,
      serving: previous?.shipGate.passed ? "model" : "prior", regression: null, durationMs: Date.now() - started, backtest: null,
    };
  }
  const { artifact, backtest } = trainDelayModel(rows, { now, challenger: opts.challenger, sigma: opts.sigma });
  // Regression guard on the last 4 weeks of test predictions.
  let regression: RetrainResult["regression"] = null;
  let promote = true;
  if (previous && backtest.predictions?.length) {
    const lastWeeks = backtest.predictions.filter((p) => p.row.t >= now.getTime() - 4 * WEEK_MS);
    const newBrier = meanBrier(lastWeeks);
    const previousBrier = artifactBrier(previous, lastWeeks.map((p) => p.row));
    regression = { newBrier: round(newBrier), previousBrier: round(previousBrier), tolerance: SHIP.regressionTolerance };
    if (Number.isFinite(previousBrier) && newBrier > previousBrier * (1 + SHIP.regressionTolerance)) promote = false;
  }
  if (promote) await deps.artifacts.put(artifact);
  deps.logger?.log(`[ml] retrain ${promote ? "promoted" : "kept previous"} ${artifact.version} rows=${rows.length} gate=${artifact.shipGate.passed}`);
  const serving = promote ? artifact : previous;
  return {
    status: promote ? "promoted" : "kept_previous",
    version: artifact.version,
    previousVersion: previous?.version ?? null,
    rows: rows.length,
    shipGate: artifact.shipGate,
    serving: serving?.shipGate.passed ? "model" : "prior",
    regression,
    durationMs: Date.now() - started,
    backtest: serializableReport(backtest),
  };
}
