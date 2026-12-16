import { SHINKANSEN_LINES as LINES } from "../types.js";
import type { GateResult } from "./artifact.js";
import { enforceOrder } from "./artifact.js";
import { applyCalibrator, fitCalibrator, type ThresholdCalibrator } from "./calibration.js";
import { type DatasetRow, type HorizonKind, N_LINES } from "./dataset.js";
import { fitGbdt, type GbdtModel, type GbdtOptions, predictGbdtLogit } from "./gbdt.js";
import { exceeds } from "./labels.js";
import { exceedanceLogits, fitOrdinal, type OrdinalParams, predictExceedance } from "./ordinal.js";
import { featureIndex, STATE_HORIZON_H } from "./features.js";
import { ordinalPrior, priorParams } from "./prior.js";
import { CENSORED_LINES } from "./routePoints.js";
import { DAY_MS, jst } from "./time.js";
import { ece, thresholdMetrics, type ThresholdMetrics } from "./metrics.js";
import { THRESHOLD_MINUTES } from "./types.js";

export const WEEK_MS = 7 * DAY_MS;
const K = [1, 2, 3] as const;

/** A fitted forecaster: P(>=10), P(>=15), P(>=30) for a row. */
export interface Forecaster {
  predict(row: DatasetRow): [number, number, number];
}

/** Per-horizon calibrators (night-before and nowcast scores behave differently), each per threshold. */
export interface HorizonCalibrators {
  night: ThresholdCalibrator[];
  nowcast: ThresholdCalibrator[];
}

export interface OrdinalFit {
  params: OrdinalParams;
  calibrators: HorizonCalibrators;
}

/** Horizon of a feature vector (night-before forecasts are more than STATE_HORIZON_H ahead). */
export function horizonOfX(x: Float64Array): HorizonKind {
  return x[LOG_HORIZON]! > Math.log1p(STATE_HORIZON_H) ? "night" : "nowcast";
}
const LOG_HORIZON = featureIndex("log_horizon");

/** Fit calibrators per horizon and threshold; a horizon with too little data uses the pooled fold. */
export function fitHorizonCalibrators(cal: readonly DatasetRow[], score: (r: DatasetRow, k: 1 | 2 | 3) => number): HorizonCalibrators {
  const fitFor = (rows: readonly DatasetRow[]) =>
    K.map((k) => {
      const { idx, y } = thresholdTargets(rows, k);
      return { cal: fitCalibrator(Float64Array.from(idx, (i) => score(rows[i]!, k)), y), n: y.length, pos: y.reduce((a, b) => a + b, 0) };
    });
  const pooled = fitFor(cal);
  const by = (h: HorizonKind) => {
    const own = fitFor(cal.filter((r) => horizonOfX(r.x) === h));
    return own.map((c, j) => (c.n >= 100 && c.pos >= 3 ? c.cal : pooled[j]!.cal));
  };
  return { night: by("night"), nowcast: by("nowcast") };
}

export function calibratorsFor(c: HorizonCalibrators, x: Float64Array): ThresholdCalibrator[] {
  return c[horizonOfX(x)];
}

/**
 * Outcome for threshold k, or null when the row cannot tell. On censored-source lines (JR East, JR
 * Hokkaido) P(>=10) and P(>=15) are only "determined" when the answer is yes (a 30+ delay), so using those
 * rows for k < 3 would bias calibration and metrics towards 1: they are excluded (the likelihood still
 * uses them exactly through the interval label).
 */
export function outcome(row: Pick<DatasetRow, "label" | "line">, k: 1 | 2 | 3): 0 | 1 | null {
  if (k < 3 && CENSORED_LINES.has(row.line)) return null;
  return exceeds(row.label, k);
}

/** y for threshold k over rows where the label determines it. */
export function thresholdTargets(rows: readonly DatasetRow[], k: 1 | 2 | 3): { idx: number[]; y: Uint8Array } {
  const idx: number[] = [];
  const ys: number[] = [];
  rows.forEach((r, i) => {
    const e = outcome(r, k);
    if (e !== null) {
      idx.push(i);
      ys.push(e);
    }
  });
  return { idx, y: Uint8Array.from(ys) };
}

/** Fit the ordinal model on `train` and per-threshold calibrators on `cal`. */
export function fitOrdinalWithCalibration(train: readonly DatasetRow[], cal: readonly DatasetRow[], sigma: number, init?: OrdinalParams): OrdinalFit {
  const fit = fitOrdinal(train, ordinalPrior(sigma), N_LINES, { init, maxIter: 50 });
  const calibrators = fitHorizonCalibrators(cal, (r, k) => exceedanceLogits(fit.params, r.x, r.lineIdx)[k - 1]!);
  return { params: fit.params, calibrators };
}

export function ordinalForecaster(f: OrdinalFit): Forecaster {
  return {
    predict(r) {
      const logits = exceedanceLogits(f.params, r.x, r.lineIdx);
      const cs = calibratorsFor(f.calibrators, r.x);
      const ps = enforceOrder(logits.map((s, k) => applyCalibrator(cs[k]!, s, { interval: false })));
      return [ps[0]!.p, ps[1]!.p, ps[2]!.p];
    },
  };
}

export const priorForecaster: Forecaster = {
  predict(r) {
    return predictExceedance(priorParams(), r.x, r.lineIdx);
  },
};

/** Climatology: base rate per (line, hour bucket, month) from training rows, shrunk to the line, then global rate. */
export function climatologyForecaster(train: readonly DatasetRow[]): Forecaster {
  const bucket = (t: number) => {
    const p = jst(t);
    const hb = p.hour < 9 ? 0 : p.hour < 17 ? 1 : p.hour < 20 ? 2 : 3;
    return `${hb}|${p.month}`;
  };
  const tables = K.map((k) => {
    const cell = new Map<string, [number, number]>();
    const line = new Map<number, [number, number]>();
    let gPos = 0;
    let gN = 0;
    for (const r of train) {
      const e = outcome(r, k);
      if (e === null) continue;
      const w = r.weight ?? 1;
      const ck = `${r.lineIdx}|${bucket(r.t)}`;
      const c = cell.get(ck) ?? [0, 0];
      c[0] += e * w;
      c[1] += w;
      cell.set(ck, c);
      const l = line.get(r.lineIdx) ?? [0, 0];
      l[0] += e * w;
      l[1] += w;
      line.set(r.lineIdx, l);
      gPos += e * w;
      gN += w;
    }
    return { cell, line, global: (gPos + 0.5) / (gN + 1) };
  });
  const M = 20;
  return {
    predict(r) {
      const ps = tables.map((tb) => {
        const l = tb.line.get(r.lineIdx) ?? [0, 0];
        const lineRate = (l[0] + M * tb.global) / (l[1] + M);
        const c = tb.cell.get(`${r.lineIdx}|${bucket(r.t)}`) ?? [0, 0];
        return (c[0] + M * lineRate) / (c[1] + M);
      });
      return [Math.max(ps[0]!, ps[1]!, ps[2]!), Math.max(ps[1]!, ps[2]!), ps[2]!];
    },
  };
}

/** GBDT challenger gate: enough labelled rows and enough 30+ events. */
export function challengerEligible(train: readonly DatasetRow[]): boolean {
  const c3 = train.filter((r) => r.label.lo === 3).length;
  return train.length >= 3000 && c3 >= 150;
}

export interface GbdtFit {
  models: GbdtModel[];
  calibrators: HorizonCalibrators;
}

export const CHALLENGER_MAX_ROWS = 10_000;

export function fitGbdtWithCalibration(train: readonly DatasetRow[], cal: readonly DatasetRow[], opts: GbdtOptions = {}): GbdtFit {
  // Bound rows for Render free: keep the most recent CHALLENGER_MAX_ROWS.
  const tr = train.length > CHALLENGER_MAX_ROWS ? train.slice(train.length - CHALLENGER_MAX_ROWS) : train;
  const models = K.map((k) => {
    const { idx, y } = thresholdTargets(tr, k);
    return fitGbdt(idx.map((i) => tr[i]!.x), y, opts);
  });
  const calibrators = fitHorizonCalibrators(cal, (r, k) => predictGbdtLogit(models[k - 1]!, r.x));
  return { models, calibrators };
}

export function gbdtForecaster(f: GbdtFit): Forecaster {
  return {
    predict(r) {
      const cs = calibratorsFor(f.calibrators, r.x);
      const ps = enforceOrder(f.models.map((m, j) => applyCalibrator(cs[j]!, predictGbdtLogit(m, r.x), { interval: false })));
      return [ps[0]!.p, ps[1]!.p, ps[2]!.p];
    },
  };
}

export interface BacktestOptions {
  sigma?: number;
  /** Only the last N test weeks (default: all weeks with >= 1 week of training and 1 of calibration). */
  weeks?: number;
  challenger?: GbdtOptions | false;
  /** The GBDT challenger is fitted only for the last N test weeks (default 4; it is the expensive part). */
  challengerWeeks?: number;
}

export interface BacktestResult {
  horizon: HorizonKind;
  threshold: 10 | 15 | 30;
  model: ThresholdMetrics;
  prior: ThresholdMetrics;
  climatology: ThresholdMetrics;
  /** Challenger metrics on the test weeks where it was fitted. */
  gbdt?: ThresholdMetrics;
  /** The ordinal model on the same rows as `gbdt` (fair comparison). */
  modelOnChallengerRows?: ThresholdMetrics;
}

export interface BacktestReport {
  generatedAt: string;
  from: string | null;
  to: string | null;
  rows: number;
  testRows: number;
  testWeeks: number;
  dataWeeks: number;
  sigma: number;
  results: BacktestResult[];
  /** Night-before gate metric: P(>=15) on exact lines + P(>=30) on censored lines. */
  gate: { model: ThresholdMetrics; perLine: Record<string, { ece: number; events: number; n: number }> } | null;
  shipGate: GateResult;
  challenger: { evaluated: boolean; wins: boolean; reasons: string[] };
  /** Per test row predictions (model), kept in memory for the regression guard; not serialized. */
  predictions?: { row: DatasetRow; model: [number, number, number] }[];
}

interface Pred {
  row: DatasetRow;
  model: [number, number, number];
  prior: [number, number, number];
  clim: [number, number, number];
  gbdt?: [number, number, number];
}

export const SHIP = { minWeeks: 8, bssClimatology: 0.05, bssPrior: 0, ece: 0.03, lineEce: 0.06, lineMinEvents: 30, regressionTolerance: 0.02 };

/**
 * Rolling-origin backtest: for each test week k, train on everything before week k - 1, calibrate on
 * week k - 1, test on week k. Never shuffled. Metrics per horizon and threshold, versus the heuristic
 * prior and climatology, plus the GBDT challenger when eligible.
 */
export function runBacktest(rowsIn: readonly DatasetRow[], opts: BacktestOptions = {}): BacktestReport {
  const rows = [...rowsIn].sort((a, b) => a.t - b.t);
  const sigma = opts.sigma ?? 0.5;
  const preds: Pred[] = [];
  const empty = (): BacktestReport => ({
    generatedAt: new Date().toISOString(), from: null, to: null, rows: rows.length, testRows: 0, testWeeks: 0, dataWeeks: 0, sigma,
    results: [], gate: null, shipGate: { passed: false, reasons: ["no data"], checks: {} }, challenger: { evaluated: false, wins: false, reasons: [] },
  });
  if (!rows.length) return empty();
  const minT = rows[0]!.t;
  const maxT = rows[rows.length - 1]!.t;
  const dataWeeks = (maxT - minT) / WEEK_MS;
  const starts: number[] = [];
  for (let ws = minT + 2 * WEEK_MS; ws <= maxT; ws += WEEK_MS) starts.push(ws);
  const chosen = opts.weeks ? starts.slice(-opts.weeks) : starts;
  let warm: OrdinalParams | undefined;
  let challengerEvaluated = false;
  const challengerFrom = chosen.length - Math.max(0, opts.challengerWeeks ?? 4);
  for (const [wi, ws] of chosen.entries()) {
    const train = rows.filter((r) => r.t < ws - WEEK_MS);
    const cal = rows.filter((r) => r.t >= ws - WEEK_MS && r.t < ws);
    const test = rows.filter((r) => r.t >= ws && r.t < ws + WEEK_MS);
    if (!train.length || !test.length) continue;
    const fit = fitOrdinalWithCalibration(train, cal, sigma, warm);
    warm = fit.params;
    const model = ordinalForecaster(fit);
    const clim = climatologyForecaster(train);
    let gb: Forecaster | null = null;
    if (opts.challenger !== false && wi >= challengerFrom && challengerEligible(train)) {
      gb = gbdtForecaster(fitGbdtWithCalibration(train, cal, opts.challenger ?? {}));
      challengerEvaluated = true;
    }
    for (const r of test) {
      preds.push({ row: r, model: model.predict(r), prior: priorForecaster.predict(r), clim: clim.predict(r), gbdt: gb?.predict(r) });
    }
  }
  if (!preds.length) return { ...empty(), dataWeeks };

  const results: BacktestResult[] = [];
  for (const horizon of ["night", "nowcast"] as const) {
    for (const k of K) {
      const sel = preds.filter((p) => p.row.horizon === horizon && outcome(p.row, k) !== null);
      if (!sel.length) continue;
      const y = Uint8Array.from(sel, (p) => outcome(p.row, k)!);
      const col = (f: (p: Pred) => [number, number, number] | undefined) => Float64Array.from(sel, (p) => f(p)?.[k - 1] ?? NaN);
      const pr = col((p) => p.prior);
      const cl = col((p) => p.clim);
      const res: BacktestResult = {
        horizon,
        threshold: THRESHOLD_MINUTES[k - 1]!,
        model: thresholdMetrics(col((p) => p.model), y, { climatology: cl, prior: pr }),
        prior: thresholdMetrics(pr, y, { climatology: cl }),
        climatology: thresholdMetrics(cl, y),
      };
      const withG = sel.filter((p) => p.gbdt);
      if (withG.length && withG.some((p) => outcome(p.row, k) === 1)) {
        const yg = Uint8Array.from(withG, (p) => outcome(p.row, k)!);
        const cg = (f: (p: Pred) => [number, number, number] | undefined) => Float64Array.from(withG, (p) => f(p)?.[k - 1] ?? NaN);
        res.gbdt = thresholdMetrics(cg((p) => p.gbdt), yg, { climatology: cg((p) => p.clim), prior: cg((p) => p.prior) });
        res.modelOnChallengerRows = thresholdMetrics(cg((p) => p.model), yg, { climatology: cg((p) => p.clim), prior: cg((p) => p.prior) });
      }
      results.push(res);
    }
  }

  // Gate metric: night-before, P(>=15) on exact lines and P(>=30) on censored lines.
  const gateSel = preds.filter((p) => p.row.horizon === "night").flatMap((p) => {
    const k = CENSORED_LINES.has(p.row.line) ? 3 : 2;
    const e = outcome(p.row, k);
    return e === null ? [] : [{ p, k, e }];
  });
  let gate: BacktestReport["gate"] = null;
  const checks: GateResult["checks"] = { dataWeeks: Math.round(dataWeeks * 10) / 10 };
  const reasons: string[] = [];
  if (dataWeeks < SHIP.minWeeks) reasons.push(`only ${dataWeeks.toFixed(1)} weeks of data (< ${SHIP.minWeeks})`);
  if (gateSel.length) {
    const y = Uint8Array.from(gateSel, (g) => g.e);
    const pm = Float64Array.from(gateSel, (g) => g.p.model[g.k - 1]!);
    const pp = Float64Array.from(gateSel, (g) => g.p.prior[g.k - 1]!);
    const pc = Float64Array.from(gateSel, (g) => g.p.clim[g.k - 1]!);
    const m = thresholdMetrics(pm, y, { climatology: pc, prior: pp });
    const perLine: Record<string, { ece: number; events: number; n: number }> = {};
    for (const line of LINES) {
      const ls = gateSel.filter((g) => g.p.row.line === line);
      if (!ls.length) continue;
      const ly = Uint8Array.from(ls, (g) => g.e);
      perLine[line] = { ece: ece(Float64Array.from(ls, (g) => g.p.model[g.k - 1]!), ly), events: ly.reduce((s, v) => s + v, 0), n: ls.length };
    }
    gate = { model: m, perLine };
    checks.bssClimatology = m.bssClimatology;
    checks.bssPrior = m.bssPrior;
    checks.ece = m.ece;
    if (!(m.bssClimatology !== null && m.bssClimatology >= SHIP.bssClimatology)) reasons.push(`BSS vs climatology ${m.bssClimatology} < ${SHIP.bssClimatology}`);
    if (!(m.bssPrior !== null && m.bssPrior >= SHIP.bssPrior)) reasons.push(`BSS vs prior ${m.bssPrior} < ${SHIP.bssPrior}`);
    if (!(m.ece <= SHIP.ece)) reasons.push(`ECE ${m.ece} > ${SHIP.ece}`);
    for (const [line, v] of Object.entries(perLine)) {
      if (v.events >= SHIP.lineMinEvents && v.ece > SHIP.lineEce) reasons.push(`${line} ECE ${v.ece.toFixed(3)} > ${SHIP.lineEce}`);
    }
  } else reasons.push("no night-before test rows");

  // Challenger: must beat the ordinal model by BSS >= 0.01 on every threshold (vs the model) and be no worse on ECE.
  const chReasons: string[] = [];
  let wins = false;
  if (challengerEvaluated && results.every((r) => r.gbdt)) {
    wins = true;
    for (const r of results) {
      const base = r.modelOnChallengerRows!;
      const skill = 1 - r.gbdt!.brier / base.brier;
      if (!(skill >= 0.01)) {
        wins = false;
        chReasons.push(`${r.horizon} P(>=${r.threshold}) skill vs ordinal ${skill.toFixed(4)} < 0.01`);
      }
      if (r.gbdt!.ece > base.ece) {
        wins = false;
        chReasons.push(`${r.horizon} P(>=${r.threshold}) ECE ${r.gbdt!.ece} > ${base.ece}`);
      }
    }
  } else chReasons.push("challenger not eligible (needs >= 3000 labelled rows and >= 150 class-3 rows)");

  const testRows = preds.length;
  return {
    generatedAt: new Date().toISOString(),
    from: new Date(minT).toISOString(),
    to: new Date(maxT).toISOString(),
    rows: rows.length,
    testRows,
    testWeeks: chosen.length,
    dataWeeks: Math.round(dataWeeks * 10) / 10,
    sigma,
    results,
    gate,
    shipGate: { passed: reasons.length === 0, reasons, checks },
    challenger: { evaluated: challengerEvaluated, wins, reasons: chReasons },
    predictions: preds.map((p) => ({ row: p.row, model: p.model })),
  };
}

/** Average Brier over the three thresholds (censoring-aware) for a set of predictions. */
export function meanBrier(preds: readonly { row: DatasetRow; model: [number, number, number] }[]): number {
  let s = 0;
  let n = 0;
  for (const p of preds) for (const k of K) {
    const e = outcome(p.row, k);
    if (e === null) continue;
    s += (p.model[k - 1]! - e) ** 2;
    n++;
  }
  return n ? s / n : NaN;
}

/** Strip in-memory fields for JSON reports. */
export function serializableReport(r: BacktestReport): Omit<BacktestReport, "predictions"> {
  const { predictions: _p, ...rest } = r;
  return rest;
}

