/** Probabilistic forecast metrics. p: predicted probabilities, y: 0/1 outcomes. */

const EPS = 1e-15;

export function brier(p: Float64Array, y: Uint8Array): number {
  if (!p.length) return NaN;
  let s = 0;
  for (let i = 0; i < p.length; i++) s += (p[i]! - y[i]!) ** 2;
  return s / p.length;
}

/** Brier skill score against a reference forecast: 1 - BS / BS_ref (> 0 = better than the reference). */
export function brierSkill(p: Float64Array, y: Uint8Array, pRef: Float64Array): number {
  const ref = brier(pRef, y);
  if (!(ref > 0)) return NaN;
  return 1 - brier(p, y) / ref;
}

export function logLoss(p: Float64Array, y: Uint8Array): number {
  if (!p.length) return NaN;
  let s = 0;
  for (let i = 0; i < p.length; i++) {
    const q = Math.min(1 - EPS, Math.max(EPS, p[i]!));
    s -= y[i] ? Math.log(q) : Math.log(1 - q);
  }
  return s / p.length;
}

export interface ReliabilityBin {
  binMean: number;
  observedRate: number;
  count: number;
}

/** Equal-mass bins (sorted by p), so rare-event forecasts still get populated bins. */
export function reliability(p: Float64Array, y: Uint8Array, bins = 10): ReliabilityBin[] {
  const n = p.length;
  if (!n) return [];
  const idx = Array.from(p.keys()).sort((a, b) => p[a]! - p[b]!);
  const out: ReliabilityBin[] = [];
  for (let b = 0; b < bins; b++) {
    const lo = Math.floor((b * n) / bins);
    const hi = Math.floor(((b + 1) * n) / bins);
    if (hi <= lo) continue;
    let sp = 0;
    let sy = 0;
    for (let k = lo; k < hi; k++) {
      sp += p[idx[k]!]!;
      sy += y[idx[k]!]!;
    }
    out.push({ binMean: sp / (hi - lo), observedRate: sy / (hi - lo), count: hi - lo });
  }
  return out;
}

/** Expected calibration error over equal-mass bins: sum_b (n_b / n) |mean p_b - rate_b|. */
export function ece(p: Float64Array, y: Uint8Array, bins = 10): number {
  const r = reliability(p, y, bins);
  const n = p.length;
  if (!n) return NaN;
  return r.reduce((s, b) => s + (b.count / n) * Math.abs(b.binMean - b.observedRate), 0);
}

/** Area under the precision-recall curve (average precision; ties handled as one threshold step). */
export function prAuc(p: Float64Array, y: Uint8Array): number {
  const idx = Array.from(p.keys()).sort((a, b) => p[b]! - p[a]!);
  let totalPos = 0;
  for (const v of y) totalPos += v;
  if (!totalPos) return NaN;
  let tp = 0;
  let fp = 0;
  let ap = 0;
  let prevRecall = 0;
  for (let i = 0; i < idx.length; ) {
    const score = p[idx[i]!]!;
    let j = i;
    while (j < idx.length && p[idx[j]!]! === score) {
      if (y[idx[j]!]) tp++;
      else fp++;
      j++;
    }
    const recall = tp / totalPos;
    const precision = tp / (tp + fp);
    ap += (recall - prevRecall) * precision;
    prevRecall = recall;
    i = j;
  }
  return ap;
}

/** ROC AUC via the rank-sum (Mann-Whitney) statistic with tie correction. */
export function rocAuc(p: Float64Array, y: Uint8Array): number {
  const idx = Array.from(p.keys()).sort((a, b) => p[a]! - p[b]!);
  let nPos = 0;
  for (const v of y) nPos += v;
  const nNeg = y.length - nPos;
  if (!nPos || !nNeg) return NaN;
  let rankSum = 0;
  for (let i = 0; i < idx.length; ) {
    let j = i;
    while (j < idx.length && p[idx[j]!]! === p[idx[i]!]!) j++;
    const avgRank = (i + 1 + j) / 2;
    for (let k = i; k < j; k++) if (y[idx[k]!]) rankSum += avgRank;
    i = j;
  }
  return (rankSum - (nPos * (nPos + 1)) / 2) / (nPos * nNeg);
}

/** Sharpness: variance of the predictions. */
export function sharpness(p: Float64Array): number {
  if (!p.length) return NaN;
  let m = 0;
  for (const v of p) m += v;
  m /= p.length;
  let s = 0;
  for (const v of p) s += (v - m) ** 2;
  return s / p.length;
}

export interface ThresholdMetrics {
  n: number;
  positives: number;
  baseRate: number;
  brier: number;
  logLoss: number;
  ece: number;
  prAuc: number;
  rocAuc: number;
  sharpness: number;
  bssClimatology: number | null;
  bssPrior: number | null;
  reliability: ReliabilityBin[];
}

export function thresholdMetrics(p: Float64Array, y: Uint8Array, refs: { climatology?: Float64Array; prior?: Float64Array } = {}): ThresholdMetrics {
  let pos = 0;
  for (const v of y) pos += v;
  const r = (x: number) => (Number.isFinite(x) ? Math.round(x * 1e5) / 1e5 : NaN);
  return {
    n: p.length,
    positives: pos,
    baseRate: r(p.length ? pos / p.length : NaN),
    brier: r(brier(p, y)),
    logLoss: r(logLoss(p, y)),
    ece: r(ece(p, y)),
    prAuc: r(prAuc(p, y)),
    rocAuc: r(rocAuc(p, y)),
    sharpness: r(sharpness(p)),
    bssClimatology: refs.climatology ? r(brierSkill(p, y, refs.climatology)) : null,
    bssPrior: refs.prior ? r(brierSkill(p, y, refs.prior)) : null,
    reliability: reliability(p, y).map((b) => ({ binMean: r(b.binMean), observedRate: r(b.observedRate), count: b.count })),
  };
}
