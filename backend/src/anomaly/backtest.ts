import { rng } from "../ml/linalg.js";
import { LineDetector } from "./detector.js";
import { DwellStats } from "./dwell.js";
import { type AnomalyModel, ANOMALY_MODEL, BASE_RATE, EMIT_P, featureVector, fitLogistic, fuseProbability, sensorLogit, signalKind } from "./model.js";
import { type SimEvent, type SimOptions, type SimRun, simulateLine } from "./simulate.js";

/**
 * Backtest of the early trouble detector on synthetic snapshot sequences: chooses k (stall threshold MAD
 * multiplier), fits the logistic combiner, and measures detection, latency, false alarms and calibration.
 * Used by `npm run eval` (gates) and `npx tsx eval/anomaly.ts` (re-fit).
 */

export const WARMUP_MIN = 90;
/** A disruption counts as observable this long after it starts (labels before that are left out). */
export const DETECTABLE_AFTER_MIN = 4;
/** After a disruption ends, operation recovers for this long: unlabeled. */
export const RECOVERY_MIN = 45;
/** Detection is scored on disruptions at least this long (shorter ones resolve before anyone could act). */
export const MATERIAL_MIN = 10;
export const K_GRID = [2, 2.5, 3, 3.5, 4, 5] as const;

export interface Row {
  x: [number, number, number];
  /** null: unlabeled (first minutes of a disruption, recovery). */
  y: 0 | 1 | null;
  run: number;
  dir: 1 | -1;
  t: number;
}

/** Scenario mix for one seed: stall, hold (gap), busy dwell (normal), plain normal with a poll outage. */
export function scenario(seed: number): SimOptions {
  const r = rng(seed * 7919 + 13);
  const dir = (r() < 0.5 ? 1 : -1) as 1 | -1;
  const nStations = 14 + Math.floor(r() * 7);
  const headwaySec = [150, 180, 240, 300][Math.floor(r() * 4)]!;
  const at = WARMUP_MIN + 10 + Math.floor(r() * 10);
  const events: SimEvent[] = [];
  switch (seed % 4) {
    case 0:
      events.push({ kind: "stall", atMin: at, durationMin: 6 + Math.floor(r() * 15), dir });
      break;
    case 1:
      events.push({ kind: "hold", atMin: at, durationMin: 15 + Math.floor(r() * 10), dir });
      break;
    case 2: {
      const busy = [Math.floor(nStations / 3), Math.floor((2 * nStations) / 3)];
      for (let i = 0; i < 4; i++) {
        events.push({ kind: "busyDwell", atMin: WARMUP_MIN + 5 + i * 12, durationSec: 150 + Math.floor(r() * 90), dir: i % 2 ? 1 : -1, station: busy[i % 2]! });
      }
      break;
    }
    default:
      events.push({ kind: "feedGap", atMin: at, durationMin: 5 });
  }
  return { seed, nStations, headwaySec, durationMin: WARMUP_MIN + 60, events };
}

/**
 * When a disruption becomes observable at all: a stall after DETECTABLE_AFTER_MIN (beyond any normal run or
 * dwell), a hold after two headways plus a minute (before that it looks like ordinary irregular spacing).
 */
function observableAfterMs(d: SimRun["disruptions"][number], headwaySec: number): number {
  return d.kind === "stall" ? DETECTABLE_AFTER_MIN * 60_000 : (2 * headwaySec + 60) * 1000;
}

function labelAt(run: SimRun, dir: 1 | -1, t: number): 0 | 1 | null {
  for (const d of run.disruptions) {
    if (d.dir !== dir) continue; // the other direction keeps running normally in the simulator
    if (t >= d.from && t < d.from + observableAfterMs(d, run.headwaySec)) return null;
    if (t >= d.from && t <= d.to) return 1;
    if (t > d.to && t <= d.to + RECOVERY_MIN * 60_000) return null;
  }
  return 0;
}

/** Run the detector over one simulated run; rows after the warm-up. */
export function detectorRows(run: SimRun, runId: number, k: number): Row[] {
  const dwell = new DwellStats(k);
  const det = new LineDetector(run.shape, dwell);
  const rows: Row[] = [];
  for (const snap of run.snapshots) {
    const disrupted = run.disruptions.some((d) => snap.t >= d.from && snap.t <= d.to + RECOVERY_MIN * 60_000);
    det.ingest(snap, { learn: !disrupted });
    if (snap.t - run.start < WARMUP_MIN * 60_000) continue;
    for (const f of det.features()) {
      rows.push({ x: featureVector(f), y: labelAt(run, f.dir, snap.t), run: runId, dir: f.dir, t: snap.t });
    }
  }
  return rows;
}

/** Case weights that make the weighted prevalence equal BASE_RATE (prior correction). */
export function baseRateWeights(y: readonly number[]): number[] {
  const n = y.length;
  const n1 = y.reduce((s, v) => s + v, 0);
  if (!n1 || n1 === n) return y.map(() => 1);
  const w1 = (BASE_RATE * n) / n1;
  const w0 = ((1 - BASE_RATE) * n) / (n - n1);
  return y.map((v) => (v ? w1 : w0));
}

/**
 * Fit the combiner. Evidence must count for, never against, a disruption: a feature whose coefficient comes out
 * negative (collinearity: queues behind a stalled train also raise the stall feature) is dropped and the rest
 * re-fitted, so P is monotone in every signal.
 */
export function fitModel(allRows: readonly Row[], k: number, lambda = 1): AnomalyModel {
  const rows = allRows.filter((r) => r.y !== null);
  const y = rows.map((r) => r.y as number);
  const w = baseRateWeights(y);
  const keep = [true, true, true];
  let beta = fitLogistic(rows.map((r) => r.x), y, w, lambda);
  for (let pass = 0; pass < 3 && beta.slice(1).some((b, j) => keep[j] && b < 0); pass++) {
    beta.slice(1).forEach((b, j) => {
      if (b < 0) keep[j] = false;
    });
    beta = fitLogistic(rows.map((r) => r.x.map((v, j) => (keep[j] ? v : 0))), y, w, lambda);
  }
  const [intercept, stall, nStalled, gap] = beta.map((b, j) => (j === 0 || keep[j - 1] ? b : 0));
  const r3 = (v: number) => Math.round(v * 1000) / 1000;
  return { version: ANOMALY_MODEL.version, k, intercept: r3(intercept!), stall: r3(stall!), nStalled: r3(nStalled!), gap: r3(gap!) };
}

export interface EvalResult {
  k: number;
  events: number;
  detected: number;
  detectionRate: number;
  medianLatencyMin: number | null;
  kindCorrect: number;
  /** Alarm episodes (P >= 0.7 outside disruptions) per 100 direction-hours of normal operation. */
  falseAlarmsPer100h: number;
  normalHours: number;
  /** Weighted (base-rate) expected calibration error, 10 bins. */
  ece: number;
}

export function evaluate(runs: readonly { run: SimRun; rows: Row[] }[], model: AnomalyModel): EvalResult {
  let events = 0;
  let detected = 0;
  let kindCorrect = 0;
  const latencies: number[] = [];
  let alarms = 0;
  let normalSnapshots = 0;
  const allP: number[] = [];
  const allY: number[] = [];
  runs.forEach(({ run, rows }) => {
    for (const e of run.disruptions) {
      if (e.to - e.from < MATERIAL_MIN * 60_000) continue;
      events++;
      const hit = rows.find((r) => r.dir === e.dir && r.t >= e.from && r.t <= e.to && fuseProbability(sensorLogit(toF(r.x), model), 0) >= EMIT_P);
      if (hit) {
        detected++;
        latencies.push((hit.t - e.from) / 60_000);
        const kind = signalKind(toF(hit.x));
        if ((e.kind === "stall" && kind === "stalled") || (e.kind === "hold" && kind === "gap")) kindCorrect++;
      }
    }
    for (const dir of [1, -1] as const) {
      let inAlarm = false;
      for (const r of rows) {
        if (r.dir !== dir || r.y === null) continue;
        const p = fuseProbability(sensorLogit(toF(r.x), model), 0);
        allP.push(p);
        allY.push(r.y);
        if (r.y === 1) {
          inAlarm = false;
          continue;
        }
        normalSnapshots++;
        if (p >= EMIT_P && !inAlarm) alarms++;
        inAlarm = p >= EMIT_P;
      }
    }
  });
  const normalHours = normalSnapshots / 60;
  latencies.sort((a, b) => a - b);
  return {
    k: model.k,
    events,
    detected,
    detectionRate: events ? detected / events : 0,
    medianLatencyMin: latencies.length ? latencies[latencies.length >> 1]! : null,
    kindCorrect,
    falseAlarmsPer100h: normalHours ? (100 * alarms) / normalHours : 0,
    normalHours,
    ece: weightedEce(allP, allY, baseRateWeights(allY)),
  };
}

function toF(x: Row["x"]) {
  return { stall: x[0], nStalled: x[1], gap: x[2] };
}

export function weightedEce(p: readonly number[], y: readonly number[], w: readonly number[], bins = 10): number {
  const sw = new Array<number>(bins).fill(0);
  const sp = new Array<number>(bins).fill(0);
  const sy = new Array<number>(bins).fill(0);
  let total = 0;
  for (let i = 0; i < p.length; i++) {
    const b = Math.min(bins - 1, Math.floor(p[i]! * bins));
    sw[b]! += w[i]!;
    sp[b]! += w[i]! * p[i]!;
    sy[b]! += w[i]! * y[i]!;
    total += w[i]!;
  }
  let e = 0;
  for (let b = 0; b < bins; b++) if (sw[b]! > 0) e += (sw[b]! / total) * Math.abs(sp[b]! / sw[b]! - sy[b]! / sw[b]!);
  return e;
}

export function simulateSeeds(seeds: readonly number[]): SimRun[] {
  return seeds.map((s) => simulateLine(scenario(s)));
}

/**
 * Objective for choosing k: detection rate, minus 0.1 per false alarm per 100 direction-hours, minus 0.02 per
 * minute of median detection latency.
 */
export const objective = (r: EvalResult) => r.detectionRate - 0.1 * r.falseAlarmsPer100h - 0.02 * (r.medianLatencyMin ?? 30);

export interface TuneResult {
  best: AnomalyModel;
  grid: { k: number; model: AnomalyModel; validation: EvalResult; objective: number }[];
}

/** Fit a model per k on `train`, score on `validation`, keep the best objective. */
export function tune(train: readonly SimRun[], validation: readonly SimRun[]): TuneResult {
  const grid: TuneResult["grid"] = [];
  for (const k of K_GRID) {
    const rows = train.flatMap((run, i) => detectorRows(run, i, k));
    const model = fitModel(rows, k);
    const val = validation.map((run, i) => ({ run, rows: detectorRows(run, 10_000 + i, k) }));
    const res = evaluate(val, model);
    grid.push({ k, model, validation: res, objective: objective(res) });
  }
  const best = grid.reduce((a, b) => (b.objective > a.objective + 1e-9 ? b : a));
  return { best: best.model, grid };
}

/** Gates for `npm run eval` on held-out seeds with the committed model. */
export function anomalyEval(gate: (name: string, value: number, op: ">=" | "<=" | "==", target: number) => void, model: AnomalyModel = ANOMALY_MODEL): EvalResult {
  const seeds = Array.from({ length: 120 }, (_, i) => 1001 + i);
  const runs = simulateSeeds(seeds).map((run, i) => ({ run, rows: detectorRows(run, i, model.k) }));
  const res = evaluate(runs, model);
  console.log(
    `\n## Early trouble detection (synthetic, ${seeds.length} runs)\n\nmaterial disruptions ${res.events}, detected ${res.detected} ` +
      `(${(res.detectionRate * 100).toFixed(1)}%), median latency ${res.medianLatencyMin?.toFixed(1)} min, kind correct ${res.kindCorrect}, ` +
      `false alarms ${res.falseAlarmsPer100h.toFixed(2)} per 100 direction-hours (${res.normalHours.toFixed(0)} h), weighted ECE ${res.ece.toFixed(4)}`,
  );
  gate("anomaly: detection of disruptions >= 10 min", res.detectionRate, ">=", 0.55);
  gate("anomaly: kind correct among detections", res.detected ? res.kindCorrect / res.detected : 0, ">=", 0.9);
  gate("anomaly: false alarms per 100 direction-hours", res.falseAlarmsPer100h, "<=", 5);
  gate("anomaly: weighted ECE at the 1% base rate", res.ece, "<=", 0.01);
  gate("anomaly: median detection latency (min)", res.medianLatencyMin ?? Infinity, "<=", 16);
  return res;
}
