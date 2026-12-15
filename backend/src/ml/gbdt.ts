import { logit, sigmoid } from "./linalg.js";

/**
 * Histogram gradient-boosted trees for binary logistic loss (the challenger model, one per threshold).
 * Quantile bins per feature, level-wise trees of fixed depth, second-order (Newton) leaf values with L2.
 */
export interface GbdtOptions {
  rounds?: number;
  depth?: number;
  learningRate?: number;
  maxBins?: number;
  lambda?: number;
  minChildHessian?: number;
}

export interface TreeNode {
  /** Split feature (-1 for a leaf). */
  f: number;
  /** Go left when x[f] <= thr. */
  thr: number;
  l: number;
  r: number;
  /** Leaf value (log-odds increment). */
  v: number;
}

export interface GbdtModel {
  base: number;
  trees: TreeNode[][];
}

function quantileThresholds(values: Float64Array, maxBins: number): number[] {
  const sorted = Float64Array.from(values).sort();
  const distinct: number[] = [];
  for (let i = 0; i < sorted.length; i++) if (i === 0 || sorted[i] !== sorted[i - 1]) distinct.push(sorted[i]!);
  if (distinct.length <= maxBins) return distinct.slice(0, -1).map((v, i) => (v + distinct[i + 1]!) / 2);
  const thr: number[] = [];
  for (let b = 1; b < maxBins; b++) {
    const q = sorted[Math.floor((b * sorted.length) / maxBins)]!;
    if (!thr.length || q > thr[thr.length - 1]!) thr.push(q);
  }
  return thr;
}

export function predictGbdtLogit(m: GbdtModel, x: ArrayLike<number>): number {
  let s = m.base;
  for (const tree of m.trees) {
    let k = 0;
    while (tree[k]!.f >= 0) k = x[tree[k]!.f]! <= tree[k]!.thr ? tree[k]!.l : tree[k]!.r;
    s += tree[k]!.v;
  }
  return s;
}

export function predictGbdt(m: GbdtModel, x: ArrayLike<number>): number {
  return sigmoid(predictGbdtLogit(m, x));
}

export function fitGbdt(X: readonly Float64Array[], y: Uint8Array, opts: GbdtOptions = {}, weights?: Float64Array): GbdtModel {
  const rounds = opts.rounds ?? 300;
  const depth = opts.depth ?? 3;
  const lr = opts.learningRate ?? 0.05;
  const maxBins = Math.min(255, opts.maxBins ?? 32);
  const lambda = opts.lambda ?? 1;
  const minH = opts.minChildHessian ?? 1;
  const n = X.length;
  const p = n ? X[0]!.length : 0;
  const w = weights ?? new Float64Array(n).fill(1);
  // Bin the data once.
  const thresholds: number[][] = [];
  const bins = new Uint8Array(n * p);
  for (let f = 0; f < p; f++) {
    const col = Float64Array.from(X, (r) => r[f]!);
    const thr = quantileThresholds(col, maxBins);
    thresholds.push(thr);
    for (let i = 0; i < n; i++) {
      let lo = 0;
      let hi = thr.length;
      while (lo < hi) {
        const mid = (lo + hi) >> 1;
        if (col[i]! <= thr[mid]!) hi = mid;
        else lo = mid + 1;
      }
      bins[i * p + f] = lo;
    }
  }
  let sw = 0;
  let sy = 0;
  for (let i = 0; i < n; i++) {
    sw += w[i]!;
    sy += w[i]! * y[i]!;
  }
  const base = logit(Math.min(0.999, Math.max(0.001, (sy + 0.5) / (sw + 1))));
  const F = new Float64Array(n).fill(base);
  const g = new Float64Array(n);
  const h = new Float64Array(n);
  const trees: TreeNode[][] = [];
  const histG = new Float64Array(p * 256);
  const histH = new Float64Array(p * 256);
  for (let round = 0; round < rounds; round++) {
    for (let i = 0; i < n; i++) {
      const q = sigmoid(F[i]!);
      g[i] = (q - y[i]!) * w[i]!;
      h[i] = Math.max(q * (1 - q), 1e-6) * w[i]!;
    }
    const tree: TreeNode[] = [];
    const build = (rows: Uint32Array, level: number): number => {
      let G = 0;
      let H = 0;
      for (const i of rows) {
        G += g[i]!;
        H += h[i]!;
      }
      const id = tree.length;
      tree.push({ f: -1, thr: 0, l: -1, r: -1, v: (-G / (H + lambda)) * lr });
      if (level >= depth || rows.length < 2) return id;
      histG.fill(0);
      histH.fill(0);
      for (const i of rows) {
        const off = i * p;
        for (let f = 0; f < p; f++) {
          const b = f * 256 + bins[off + f]!;
          histG[b]! += g[i]!;
          histH[b]! += h[i]!;
        }
      }
      const parent = (G * G) / (H + lambda);
      let best = { gain: 1e-9, f: -1, b: -1 };
      for (let f = 0; f < p; f++) {
        const nb = thresholds[f]!.length;
        let GL = 0;
        let HL = 0;
        for (let b = 0; b < nb; b++) {
          GL += histG[f * 256 + b]!;
          HL += histH[f * 256 + b]!;
          const GR = G - GL;
          const HR = H - HL;
          if (HL < minH || HR < minH) continue;
          const gain = (GL * GL) / (HL + lambda) + (GR * GR) / (HR + lambda) - parent;
          if (gain > best.gain) best = { gain, f, b };
        }
      }
      if (best.f < 0) return id;
      const left: number[] = [];
      const right: number[] = [];
      for (const i of rows) (bins[i * p + best.f]! <= best.b ? left : right).push(i);
      const node = tree[id]!;
      node.f = best.f;
      node.thr = thresholds[best.f]![best.b]!;
      node.l = build(Uint32Array.from(left), level + 1);
      node.r = build(Uint32Array.from(right), level + 1);
      return id;
    };
    build(Uint32Array.from({ length: n }, (_, i) => i), 0);
    for (let i = 0; i < n; i++) {
      let k = 0;
      const x = X[i]!;
      while (tree[k]!.f >= 0) k = x[tree[k]!.f]! <= tree[k]!.thr ? tree[k]!.l : tree[k]!.r;
      F[i]! += tree[k]!.v;
    }
    trees.push(tree);
  }
  return { base, trees };
}
