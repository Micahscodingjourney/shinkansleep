import { sigmoid } from "./linalg.js";

/**
 * Post-hoc calibration of model scores (log-odds) per threshold, fitted on the most recent calibration
 * fold, never on training rows.
 */
export interface PlattParams {
  a: number;
  b: number;
}

/** Platt scaling with Platt's smoothed targets, fitted by Newton's method on (a, b). */
export function fitPlatt(scores: Float64Array, y: Uint8Array, weights?: Float64Array): PlattParams {
  let nPos = 0;
  let nNeg = 0;
  for (let i = 0; i < y.length; i++) (y[i] ? (nPos += weights?.[i] ?? 1) : (nNeg += weights?.[i] ?? 1));
  const tPos = (nPos + 1) / (nPos + 2);
  const tNeg = 1 / (nNeg + 2);
  let a = 1;
  let b = 0;
  const lambda = 1e-6;
  for (let it = 0; it < 100; it++) {
    let g0 = lambda * (a - 1);
    let g1 = 0;
    let h00 = lambda;
    let h01 = 0;
    let h11 = 1e-9;
    for (let i = 0; i < scores.length; i++) {
      const w = weights?.[i] ?? 1;
      const s = scores[i]!;
      const p = sigmoid(a * s + b);
      const t = y[i] ? tPos : tNeg;
      const d = (p - t) * w;
      const v = p * (1 - p) * w;
      g0 += d * s;
      g1 += d;
      h00 += v * s * s;
      h01 += v * s;
      h11 += v;
    }
    const det = h00 * h11 - h01 * h01;
    if (!(Math.abs(det) > 1e-18)) break;
    const da = (h11 * g0 - h01 * g1) / det;
    const db = (h00 * g1 - h01 * g0) / det;
    a -= da;
    b -= db;
    if (Math.abs(da) + Math.abs(db) < 1e-10) break;
  }
  return { a, b };
}

export function applyPlatt(p: PlattParams, score: number): number {
  return sigmoid(p.a * score + p.b);
}

/** Monotone step function from PAV; predictions interpolate linearly between block centres. */
export interface IsotonicModel {
  x: number[];
  y: number[];
}

/** Pool-adjacent-violators over (score, y) sorted by score; returns blocks with mean score and mean y. */
function pav(xs: Float64Array, ys: Float64Array, ws: Float64Array): { x: number; y: number; w: number; lo: number; hi: number }[] {
  const blocks: { sx: number; sy: number; w: number; lo: number; hi: number }[] = [];
  for (let i = 0; i < xs.length; i++) {
    blocks.push({ sx: xs[i]! * ws[i]!, sy: ys[i]! * ws[i]!, w: ws[i]!, lo: xs[i]!, hi: xs[i]! });
    while (blocks.length > 1) {
      const b = blocks[blocks.length - 1]!;
      const a = blocks[blocks.length - 2]!;
      // Merge ties in score and order violations.
      if (a.sy / a.w >= b.sy / b.w || a.hi === b.lo) {
        blocks.pop();
        a.sx += b.sx;
        a.sy += b.sy;
        a.w += b.w;
        a.hi = b.hi;
      } else break;
    }
  }
  return blocks.map((b) => ({ x: b.sx / b.w, y: b.sy / b.w, w: b.w, lo: b.lo, hi: b.hi }));
}

function sortedByScore(scores: Float64Array, y: Uint8Array | Float64Array) {
  const idx = Array.from(scores.keys()).sort((i, j) => scores[i]! - scores[j]!);
  return {
    xs: Float64Array.from(idx, (i) => scores[i]!),
    ys: Float64Array.from(idx, (i) => y[i]!),
  };
}

export function fitIsotonic(scores: Float64Array, y: Uint8Array): IsotonicModel {
  const { xs, ys } = sortedByScore(scores, y);
  const blocks = pav(xs, ys, new Float64Array(xs.length).fill(1));
  return { x: blocks.map((b) => b.x), y: blocks.map((b) => b.y) };
}

export function applyIsotonic(m: IsotonicModel, score: number): number {
  const { x, y } = m;
  if (!x.length) return 0.5;
  if (score <= x[0]!) return y[0]!;
  if (score >= x[x.length - 1]!) return y[y.length - 1]!;
  let lo = 0;
  let hi = x.length - 1;
  while (hi - lo > 1) {
    const mid = (lo + hi) >> 1;
    if (x[mid]! <= score) lo = mid;
    else hi = mid;
  }
  const f = (score - x[lo]!) / (x[hi]! - x[lo]! || 1);
  return y[lo]! + f * (y[hi]! - y[lo]!);
}

/**
 * Inductive Venn-Abers predictor: isotonic fits on the calibration set plus the test point labelled 0 and
 * labelled 1 give p0 <= p1; the merged point estimate is p1 / (1 - p0 + p1). Validity holds under
 * exchangeability; the interval width shows how much the calibration data can say about this score.
 */
export function vennAbers(calScores: Float64Array, calY: Uint8Array, score: number): { p0: number; p1: number; p: number } {
  const n = calScores.length;
  const { xs, ys } = sortedByScore(calScores, calY);
  // Insert the test score at its sorted position (after ties).
  let pos = 0;
  while (pos < n && xs[pos]! <= score) pos++;
  const xs2 = new Float64Array(n + 1);
  const ys2 = new Float64Array(n + 1);
  xs2.set(xs.subarray(0, pos), 0);
  xs2[pos] = score;
  xs2.set(xs.subarray(pos), pos + 1);
  ys2.set(ys.subarray(0, pos), 0);
  ys2.set(ys.subarray(pos), pos + 1);
  const w = new Float64Array(n + 1).fill(1);
  const valueAt = (label: number) => {
    ys2[pos] = label;
    const blocks = pav(xs2, ys2, w);
    for (const b of blocks) if (score >= b.lo && score <= b.hi) return b.y;
    return label;
  };
  const p0 = valueAt(0);
  const p1 = valueAt(1);
  return { p0, p1, p: p1 / (1 - p0 + p1) };
}

/** Isotonic needs enough events to be stable; Platt otherwise. */
export const ISOTONIC_MIN_POSITIVES = 200;
export function chooseCalibrator(nPositives: number): "platt" | "isotonic" {
  return nPositives >= ISOTONIC_MIN_POSITIVES ? "isotonic" : "platt";
}

/** Serializable calibrator for one threshold, with a bounded calibration sample for Venn-Abers. */
export interface ThresholdCalibrator {
  kind: "platt" | "isotonic" | "identity";
  platt?: PlattParams;
  isotonic?: IsotonicModel;
  /** Calibration scores and labels (subsampled, rounded) for Venn-Abers intervals. */
  calScores: number[];
  calY: number[];
  nCal: number;
  nPositives: number;
  /** When negatives were stride-subsampled for storage: the stride (Venn-Abers output is corrected for it). */
  negStride?: number;
}

export const MAX_CAL_POINTS = 800;

export function fitCalibrator(scores: Float64Array, y: Uint8Array): ThresholdCalibrator {
  let nPos = 0;
  for (const v of y) nPos += v;
  const kind = scores.length < 20 || nPos === 0 || nPos === y.length ? "identity" : chooseCalibrator(nPos);
  // Keep every positive (they are rare) and a stride sample of negatives.
  const pos: number[] = [];
  const neg: number[] = [];
  for (let i = 0; i < y.length; i++) (y[i] ? pos : neg).push(i);
  const budget = Math.max(0, MAX_CAL_POINTS - Math.min(pos.length, MAX_CAL_POINTS / 2));
  const stride = Math.max(1, neg.length / Math.max(1, budget));
  const keep = [...pos.slice(0, MAX_CAL_POINTS / 2)];
  for (let i = 0; i < neg.length && keep.length < MAX_CAL_POINTS; i += stride) keep.push(neg[Math.floor(i)]!);
  // Large calibration sets are stored subsampled (artifact < 50 KB); applyCalibrator corrects the odds.
  const useAll = y.length <= MAX_CAL_POINTS;
  const sel = useAll ? Array.from(y.keys()) : keep;
  const cal: ThresholdCalibrator = {
    kind,
    calScores: sel.map((i) => Math.round(scores[i]! * 1e4) / 1e4),
    calY: sel.map((i) => y[i]!),
    nCal: y.length,
    nPositives: nPos,
  };
  if (kind === "platt") cal.platt = fitPlatt(scores, y);
  if (kind === "isotonic") cal.isotonic = fitIsotonic(scores, y);
  if (!useAll) cal.negStride = stride;
  return cal;
}

export interface CalibratedProbability {
  p: number;
  interval: [number, number];
}

export function applyCalibrator(c: ThresholdCalibrator, score: number, opts: { interval?: boolean } = {}): CalibratedProbability {
  let p: number;
  if (c.kind === "platt" && c.platt) p = applyPlatt(c.platt, score);
  else if (c.kind === "isotonic" && c.isotonic) p = applyIsotonic(c.isotonic, score);
  else p = sigmoid(score);
  let interval: [number, number];
  if (opts.interval === false) {
    interval = [p, p];
  } else if (c.calScores.length >= 20 && c.nPositives > 0) {
    const va = vennAbers(Float64Array.from(c.calScores), Uint8Array.from(c.calY), score);
    let [p0, p1] = [va.p0, va.p1];
    if (c.negStride && c.negStride > 1) {
      // Undo negative subsampling: odds scale by 1 / stride.
      const fix = (q: number) => (q <= 0 ? 0 : q >= 1 ? 1 : q / (q + (1 - q) * c.negStride!));
      p0 = fix(p0);
      p1 = fix(p1);
    }
    interval = [Math.min(p0, p), Math.max(p1, p)];
  } else {
    interval = pseudoCountInterval(p, 10);
  }
  return { p, interval };
}

/** Wide interval for uncalibrated probabilities: normal approximation with n0 pseudo-observations. */
export function pseudoCountInterval(p: number, n0: number): [number, number] {
  const half = 1.645 * Math.sqrt((p * (1 - p)) / (n0 + 1));
  return [Math.max(0, p - half), Math.min(1, p + half)];
}
