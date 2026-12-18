import type { Network } from "./network.js";
import { type GnnWeights, HEAD_LINE_FEATURES, HORIZONS_MIN, NUM_FEATURES, WINDOW_STEPS } from "./types.js";

/**
 * Pure-TypeScript inference of the spatio-temporal GNN (no dependencies; runs on Render's 512 MB).
 *
 * Architecture ("stgnn-v1"), in the spirit of STGCN (Yu, Yin & Zhu 2018, "Spatio-temporal graph convolutional
 * networks: a deep learning framework for traffic forecasting", IJCAI) and DCRNN (Li, Yu, Shahabi & Liu 2018,
 * "Diffusion convolutional recurrent neural network: data-driven traffic forecasting", ICLR), kept tiny:
 *   per step s:  H1 = relu(A_hat X_s W1^T + b1);  H2 = relu(A_hat H1 W2^T + b2)       (two GCN layers, Kipf & Welling 2017)
 *                h  = GRUCell([X_s ; H2], h)                                          (shared over nodes, Cho et al. 2014)
 *   per line L:  z_L = [mean_{v in L} h_v ; max_{v in L} h_v ; X_last(L)[0, 1, 2, 5]]
 *                p_L,k = sigmoid(head_k . z_L + head_b_k + (1 - delayedNow_L) lineBias_L,k)   (k = 15/30/60 min)
 * The per-line offset applies only while the line is not delayed now (feature 5), so the model nests the gate's
 * baseline exactly: with the hidden part of the head at zero it is "delayed now persists" (a global rate) for
 * delayed lines and a per-line base rate otherwise. The trainer starts from that point.
 * Mirrors `forecast/shinkansleep_forecast/graph/model.py` (PyTorch); `test/graph/parity.test.ts` checks the
 * outputs against PyTorch's within 1e-5 on a fixture PyTorch wrote.
 */

const sigmoid = (v: number) => (v >= 0 ? 1 / (1 + Math.exp(-v)) : Math.exp(v) / (1 + Math.exp(v)));

function shape(m: unknown, rows: number, cols: number, name: string): string | null {
  if (!Array.isArray(m) || m.length !== rows) return `${name}: expected ${rows} rows`;
  for (const r of m) {
    if (!Array.isArray(r) || r.length !== cols) return `${name}: expected ${cols} columns`;
    for (const v of r) if (typeof v !== "number" || !Number.isFinite(v)) return `${name}: non-finite value`;
  }
  return null;
}
function vec(v: unknown, n: number, name: string): string | null {
  if (!Array.isArray(v) || v.length !== n) return `${name}: expected length ${n}`;
  for (const x of v) if (typeof x !== "number" || !Number.isFinite(x)) return `${name}: non-finite value`;
  return null;
}

/** Shape and value checks for uploaded weights (empty = valid). Sizes are capped so a bad upload cannot exhaust memory. */
export function checkWeights(w: GnnWeights, net: Network): string[] {
  const errs: string[] = [];
  const push = (e: string | null) => e && errs.push(e);
  if (w?.schemaVersion !== 1) return ["schemaVersion must be 1"];
  if (w.arch !== "stgnn-v1") errs.push("arch must be stgnn-v1");
  if (w.networkHash !== net.json.hash) errs.push(`networkHash ${w.networkHash} does not match the server's network ${net.json.hash}`);
  if (w.numFeatures !== NUM_FEATURES) errs.push(`numFeatures must be ${NUM_FEATURES}`);
  if (w.windowSteps !== WINDOW_STEPS) errs.push(`windowSteps must be ${WINDOW_STEPS}`);
  if (JSON.stringify(w.horizonsMin) !== JSON.stringify(HORIZONS_MIN)) errs.push(`horizonsMin must be ${JSON.stringify(HORIZONS_MIN)}`);
  for (const k of ["hidden1", "hidden2", "gruHidden"] as const) if (!Number.isInteger(w[k]) || w[k] < 1 || w[k] > 64) errs.push(`${k} must be an integer in 1..64`);
  if (errs.length) return errs;
  const F = NUM_FEATURES;
  const G = w.gruHidden;
  const H = HORIZONS_MIN.length;
  push(shape(w.gc1?.w, w.hidden1, F, "gc1.w"));
  push(vec(w.gc1?.b, w.hidden1, "gc1.b"));
  push(shape(w.gc2?.w, w.hidden2, w.hidden1, "gc2.w"));
  push(vec(w.gc2?.b, w.hidden2, "gc2.b"));
  push(shape(w.gru?.wIh, 3 * G, F + w.hidden2, "gru.wIh"));
  push(shape(w.gru?.wHh, 3 * G, G, "gru.wHh"));
  push(vec(w.gru?.bIh, 3 * G, "gru.bIh"));
  push(vec(w.gru?.bHh, 3 * G, "gru.bHh"));
  push(shape(w.head?.w, H, 2 * G + HEAD_LINE_FEATURES.length, "head.w"));
  push(vec(w.head?.b, H, "head.b"));
  push(shape(w.lineBias, net.lines.length, H, "lineBias"));
  return errs;
}

/** x [nodes x inDim] -> x W^T [nodes x outDim] (W is [outDim][inDim]). */
function linear(x: Float64Array, n: number, inDim: number, w: number[][], outDim: number): Float64Array {
  const y = new Float64Array(n * outDim);
  for (let i = 0; i < n; i++) {
    const xo = i * inDim;
    const yo = i * outDim;
    for (let o = 0; o < outDim; o++) {
      const row = w[o]!;
      let s = 0;
      for (let d = 0; d < inDim; d++) s += row[d]! * x[xo + d]!;
      y[yo + o] = s;
    }
  }
  return y;
}

function gcn(net: Network, x: Float64Array, inDim: number, layer: { w: number[][]; b: number[] }): Float64Array {
  const outDim = layer.b.length;
  const y = net.propagate(linear(x, net.numNodes, inDim, layer.w, outDim), outDim);
  for (let i = 0; i < y.length; i++) y[i] = Math.max(0, y[i]! + layer.b[i % outDim]!);
  return y;
}

/**
 * Forward pass. `window`: WINDOW_STEPS arrays of [nodes x F] (features.ts). Returns p[line][horizon] in
 * network.json's line order.
 */
export function infer(net: Network, w: GnnWeights, window: readonly Float64Array[]): number[][] {
  const N = net.numNodes;
  const F = NUM_FEATURES;
  const G = w.gruHidden;
  const I = F + w.hidden2;
  let h = new Float64Array(N * G);
  for (const x of window) {
    const h1 = gcn(net, x, F, w.gc1);
    const h2 = gcn(net, h1, w.hidden1, w.gc2);
    const inp = new Float64Array(N * I);
    for (let i = 0; i < N; i++) {
      for (let d = 0; d < F; d++) inp[i * I + d] = x[i * F + d]!;
      for (let d = 0; d < w.hidden2; d++) inp[i * I + F + d] = h2[i * w.hidden2 + d]!;
    }
    const gi = linear(inp, N, I, w.gru.wIh, 3 * G);
    const gh = linear(h, N, G, w.gru.wHh, 3 * G);
    const next = new Float64Array(N * G);
    for (let i = 0; i < N; i++) {
      const o = i * 3 * G;
      for (let g = 0; g < G; g++) {
        const r = sigmoid(gi[o + g]! + w.gru.bIh[g]! + gh[o + g]! + w.gru.bHh[g]!);
        const z = sigmoid(gi[o + G + g]! + w.gru.bIh[G + g]! + gh[o + G + g]! + w.gru.bHh[G + g]!);
        const nn = Math.tanh(gi[o + 2 * G + g]! + w.gru.bIh[2 * G + g]! + r * (gh[o + 2 * G + g]! + w.gru.bHh[2 * G + g]!));
        next[i * G + g] = (1 - z) * nn + z * h[i * G + g]!;
      }
    }
    h = next;
  }
  const last = window[window.length - 1]!;
  return net.lines.map((_, li) => {
    const nodes = net.lineNodes[li]!;
    const z = new Float64Array(2 * G + HEAD_LINE_FEATURES.length);
    for (let g = 0; g < G; g++) {
      let s = 0;
      let m = -Infinity;
      for (const i of nodes) {
        const v = h[i * G + g]!;
        s += v;
        if (v > m) m = v;
      }
      z[g] = nodes.length ? s / nodes.length : 0;
      z[G + g] = nodes.length ? m : 0;
    }
    const first = nodes[0];
    HEAD_LINE_FEATURES.forEach((f, d) => (z[2 * G + d] = first === undefined ? 0 : last[first * F + f]!));
    return HORIZONS_MIN.map((_, k) => {
      const delayedNow = first === undefined ? 0 : last[first * F + 5]!;
      let s = w.head.b[k]! + (1 - delayedNow) * w.lineBias[li]![k]!;
      const row = w.head.w[k]!;
      for (let d = 0; d < z.length; d++) s += row[d]! * z[d]!;
      return sigmoid(s);
    });
  });
}
