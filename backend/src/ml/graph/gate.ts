import { type LineNow, diffuse } from "./diffusion.js";
import type { StateGrid } from "./features.js";
import { infer } from "./infer.js";
import { type GnnWeights, type GraphGate, HORIZONS_MIN, type HorizonScore, STEP_MIN } from "./types.js";

/**
 * Backtest gate for the GNN, like ml/foundation's: the server scores the uploaded weights on its own history
 * with the same code that serves them (infer.ts), and serves the model only if it wins.
 *
 * Out of sample: only origins at or after the upload's `trainedThrough` are scored (the trainer holds those days
 * out). The baseline to beat (docs/WAVE3.md section 2) is "delayed now persists" + a per-line prior:
 *   delayed now (>= 10 min or suspended): p = pi_h, the network-wide rate at which a delay is still there h min later;
 *   otherwise:                            p = q_L,h, line L's rate of a 10+ min delay h min after a normal bin;
 * both estimated on the grid's bins before `trainedThrough` (the same training period), Beta-smoothed
 * (q towards the network rate with 20 pseudo-windows; pi with a uniform prior). The diffusion baseline
 * (diffusion.ts, served while no model passes) is scored too, for the record.
 *
 * Rule: >= GATE_MIN_ORIGINS scored origins, >= GATE_MIN_EVENTS positive (line, origin) labels at every horizon,
 * and a strictly lower Brier score than the baseline at every horizon (15, 30 and 60 min). Origins every hour.
 */

export const GATE_MIN_ORIGINS = 72;
export const GATE_MIN_EVENTS = 10;
export const GATE_STRIDE_BINS = 4;
const PRIOR_PSEUDO = 20;
const EPS = 1e-6;

const KIND_NAME = ["normal", "notice", "delayed", "suspended"] as const;

export interface BaselinePrior {
  /** q[line][horizon]: P(delayed at +h | not delayed now). */
  q: number[][];
  /** pi[horizon]: P(delayed at +h | delayed now). */
  pi: number[];
}

/** Fit the baseline's rates on origins b in [0, endBin). */
export function fitBaseline(grid: StateGrid, endBin: number): BaselinePrior {
  const L = grid.net.lines.length;
  const H = HORIZONS_MIN.length;
  const ev = Array.from({ length: L }, () => new Array<number>(H).fill(0));
  const n = Array.from({ length: L }, () => new Array<number>(H).fill(0));
  const pe = new Array<number>(H).fill(0);
  const pn = new Array<number>(H).fill(0);
  for (let li = 0; li < L; li++) {
    for (let b = 0; b < endBin; b++) {
      const now = grid.delayed(li, b);
      if (now === null) continue;
      HORIZONS_MIN.forEach((h, k) => {
        const fut = grid.delayed(li, b + h / STEP_MIN);
        if (fut === null || b + h / STEP_MIN >= endBin) return;
        if (now) {
          pn[k]!++;
          if (fut) pe[k]!++;
        } else {
          n[li]![k]!++;
          if (fut) ev[li]![k]!++;
        }
      });
    }
  }
  const net = HORIZONS_MIN.map((_, k) => {
    let e = 0;
    let m = 0;
    for (let li = 0; li < L; li++) {
      e += ev[li]![k]!;
      m += n[li]![k]!;
    }
    return (e + 0.5) / (m + 1);
  });
  return {
    q: ev.map((row, li) => row.map((e, k) => (e + PRIOR_PSEUDO * net[k]!) / (n[li]![k]! + PRIOR_PSEUDO))),
    pi: pe.map((e, k) => (e + 1) / (pn[k]! + 2)),
  };
}

export function baselineP(grid: StateGrid, prior: BaselinePrior, li: number, b: number, k: number): number {
  return grid.delayed(li, b) ? prior.pi[k]! : prior.q[li]![k]!;
}

/** The grid's state at bin b as the diffusion baseline's input. */
export function lineStatesAt(grid: StateGrid, b: number): Map<(typeof grid.net.lines)[number], LineNow> {
  const m = new Map<(typeof grid.net.lines)[number], LineNow>();
  grid.net.lines.forEach((line, li) => {
    const s = grid.line(li, b);
    if (s.kind < 0) m.set(line, { kind: "unknown", delayMinutes: null });
    else m.set(line, { kind: KIND_NAME[s.kind]!, delayMinutes: KIND_NAME[s.kind] === "delayed" ? s.delay : null });
  });
  return m;
}

const logLoss = (p: number, y: number) => -(y * Math.log(Math.max(EPS, p)) + (1 - y) * Math.log(Math.max(EPS, 1 - p)));
const r4 = (v: number) => Math.round(v * 1e4) / 1e4;

/** Score the model, the baseline and the diffusion on origins [startBin, grid end), every GATE_STRIDE_BINS. */
export function evaluateGraphGate(grid: StateGrid, weights: GnnWeights, startBin: number, now: Date): GraphGate {
  const prior = fitBaseline(grid, startBin);
  const H = HORIZONS_MIN.length;
  const acc = HORIZONS_MIN.map(() => ({ n: 0, events: 0, bm: 0, bb: 0, bd: 0, lm: 0, lb: 0 }));
  const maxAhead = HORIZONS_MIN[H - 1]! / STEP_MIN;
  let origins = 0;
  const first = Math.max(startBin, 0);
  for (let b = first; b + maxAhead < grid.nBins; b += GATE_STRIDE_BINS) {
    const labels = grid.labels(b);
    if (!labels.some((row) => row.some((y) => y !== null))) continue;
    origins++;
    const pm = infer(grid.net, weights, grid.features(b));
    const pd = diffuse(grid.net, lineStatesAt(grid, b), (li, h) => prior.q[li]![HORIZONS_MIN.indexOf(h as (typeof HORIZONS_MIN)[number])]!).p;
    labels.forEach((row, li) =>
      row.forEach((y, k) => {
        if (y === null) return;
        const a = acc[k]!;
        const m = pm[li]![k]!;
        const base = baselineP(grid, prior, li, b, k);
        const d = pd[li]![k]!;
        a.n++;
        a.events += y;
        a.bm += (m - y) ** 2;
        a.bb += (base - y) ** 2;
        a.bd += (d - y) ** 2;
        a.lm += logLoss(m, y);
        a.lb += logLoss(base, y);
      }),
    );
  }
  const horizons: HorizonScore[] = acc.map((a, k) => ({
    horizonMin: HORIZONS_MIN[k]!,
    n: a.n,
    events: a.events,
    brierModel: a.n ? r4(a.bm / a.n) : NaN,
    brierBaseline: a.n ? r4(a.bb / a.n) : NaN,
    brierDiffusion: a.n ? r4(a.bd / a.n) : NaN,
    logLossModel: a.n ? r4(a.lm / a.n) : NaN,
    logLossBaseline: a.n ? r4(a.lb / a.n) : NaN,
  }));
  const fromT = new Date(grid.t0 + first * STEP_MIN * 60_000).toISOString();
  const toT = new Date(grid.t0 + grid.nBins * STEP_MIN * 60_000).toISOString();
  const base = { evaluatedAt: now.toISOString(), from: fromT, to: toT, origins, horizons: horizons.map((h) => ({ ...h, brierModel: nz(h.brierModel), brierBaseline: nz(h.brierBaseline), brierDiffusion: nz(h.brierDiffusion), logLossModel: nz(h.logLossModel), logLossBaseline: nz(h.logLossBaseline) })) };
  const no = (reason: string): GraphGate => ({ ...base, useModel: false, reason });
  if (origins < GATE_MIN_ORIGINS) return no(`only ${origins} scored origins (< ${GATE_MIN_ORIGINS})`);
  for (let k = 0; k < H; k++) {
    const a = acc[k]!;
    const h = HORIZONS_MIN[k];
    if (a.events < GATE_MIN_EVENTS) return no(`only ${a.events} delays at +${h} min (< ${GATE_MIN_EVENTS})`);
    if (!(a.bm < a.bb)) return no(`Brier at +${h} min ${horizons[k]!.brierModel} not below the baseline's ${horizons[k]!.brierBaseline}`);
  }
  return { ...base, useModel: true, reason: `Brier below the baseline at ${HORIZONS_MIN.map((h, k) => `+${h} (${horizons[k]!.brierModel} < ${horizons[k]!.brierBaseline})`).join(", ")}` };
}

/** JSON has no NaN: store -1 for "no data". */
const nz = (v: number) => (Number.isFinite(v) ? v : -1);
