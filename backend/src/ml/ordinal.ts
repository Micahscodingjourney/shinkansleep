import { choleskySolve, logSigmoid, sigmoid } from "./linalg.js";
import type { OrdinalLabel } from "./types.js";

/**
 * Proportional-odds (cumulative logit) model with line-specific, order-preserving thresholds and an
 * interval-censored likelihood, fitted by MAP with Newton-Raphson.
 *
 *   P(Y >= k | x, line l) = sigmoid(eta - tau_{l,k}),  eta = w . x,  k = 1, 2, 3
 *   tau_{l,1} = a1 + d_{l,1}
 *   tau_{l,k} = tau_{l,k-1} + exp(a_k + d_{l,k})     (k = 2, 3)  => tau_{l,1} < tau_{l,2} < tau_{l,3} always
 *
 * so the three exceedance curves never cross, for every line, by construction. A censored label [lo, hi]
 * contributes P(lo <= Y <= hi) = P(Y >= lo) - P(Y >= hi + 1), which is exact for this model.
 *
 * Priors (MAP): w ~ N(wPrior, sigma^2), a ~ N(aPrior, s^2), d ~ N(0, tau^2). With little data the fit is
 * the prior (the heuristic model); the line deltas shrink to the pooled thresholds.
 */
export interface OrdinalParams {
  w: Float64Array;
  /** Global threshold parameters [a1, a2, a3] (a2, a3 are log-increments). */
  a: [number, number, number];
  /** Line deltas, nLines x 3, row-major. */
  d: Float64Array;
}

export interface OrdinalRow {
  x: Float64Array;
  lineIdx: number;
  label: OrdinalLabel;
  weight?: number;
}

export interface OrdinalPrior {
  w: Float64Array;
  a: [number, number, number];
  /** Prior sd of w (scalar or per feature). */
  sigma: number | Float64Array;
  /** Prior sd of a. */
  s: number;
  /** Prior sd of line deltas. */
  tau: number;
}

export interface FitOptions {
  maxIter?: number;
  tol?: number;
  /** Warm start. */
  init?: OrdinalParams;
}

export interface FitResult {
  params: OrdinalParams;
  iterations: number;
  converged: boolean;
  gradNorm: number;
  objective: number;
}

/** Line thresholds tau_{l,1..3}. */
export function thresholds(params: OrdinalParams, lineIdx: number): [number, number, number] {
  const d = params.d;
  const b = lineIdx * 3;
  const t1 = params.a[0] + d[b]!;
  const t2 = t1 + Math.exp(params.a[1] + d[b + 1]!);
  const t3 = t2 + Math.exp(params.a[2] + d[b + 2]!);
  return [t1, t2, t3];
}

export function linearPredictor(w: Float64Array, x: Float64Array): number {
  let eta = 0;
  for (let i = 0; i < x.length; i++) if (x[i] !== 0) eta += w[i]! * x[i]!;
  return eta;
}

/** [P(Y>=1), P(Y>=2), P(Y>=3)] (non-increasing). */
export function predictExceedance(params: OrdinalParams, x: Float64Array, lineIdx: number): [number, number, number] {
  const eta = linearPredictor(params.w, x);
  const t = thresholds(params, lineIdx);
  return [sigmoid(eta - t[0]), sigmoid(eta - t[1]), sigmoid(eta - t[2])];
}

/** Log-odds of P(Y >= k) (the "scores" calibration works on). */
export function exceedanceLogits(params: OrdinalParams, x: Float64Array, lineIdx: number): [number, number, number] {
  const eta = linearPredictor(params.w, x);
  const t = thresholds(params, lineIdx);
  return [eta - t[0], eta - t[1], eta - t[2]];
}

/** log P(lo <= Y <= hi) given u_k = eta - tau_k. */
export function rowLogLik(u: readonly number[], label: OrdinalLabel): number {
  const { lo, hi } = label;
  if (lo === 0 && hi === 3) return 0;
  if (lo === 0) return logSigmoid(-u[hi]!); // 1 - sigma(u_{hi+1}); u index hi corresponds to k = hi + 1
  if (hi === 3) return logSigmoid(u[lo - 1]!);
  const x = u[lo - 1]!;
  const y = u[hi]!;
  // sigma(x) - sigma(y) = sigma(x) sigma(-y) (1 - e^(y - x)), x > y.
  const diff = -Math.expm1(y - x);
  return logSigmoid(x) + logSigmoid(-y) + Math.log(Math.max(diff, 1e-300));
}

export function zeroParams(p: number, nLines: number): OrdinalParams {
  return { w: new Float64Array(p), a: [0, 0, 0], d: new Float64Array(nLines * 3) };
}

export function cloneParams(q: OrdinalParams): OrdinalParams {
  return { w: Float64Array.from(q.w), a: [...q.a] as [number, number, number], d: Float64Array.from(q.d) };
}

/** Flatten [w, a, d]. */
export function packParams(q: OrdinalParams): Float64Array {
  const out = new Float64Array(q.w.length + 3 + q.d.length);
  out.set(q.w, 0);
  out.set(q.a, q.w.length);
  out.set(q.d, q.w.length + 3);
  return out;
}

export function unpackParams(v: Float64Array, p: number, nLines: number): OrdinalParams {
  return {
    w: v.slice(0, p),
    a: [v[p]!, v[p + 1]!, v[p + 2]!],
    d: v.slice(p + 3, p + 3 + nLines * 3),
  };
}

/**
 * Negative log posterior, its gradient and (optionally) Hessian, over packed parameters.
 * Per row, the log-likelihood depends on at most two cut scores u_a, u_b; derivatives are taken w.r.t.
 * them analytically and chained through u_k = w.x - tau_{l,k}(a, d).
 */
export function objective(
  v: Float64Array,
  rows: readonly OrdinalRow[],
  prior: OrdinalPrior,
  nLines: number,
  wantHessian: boolean,
): { f: number; g: Float64Array; H: Float64Array | null } {
  const p = prior.w.length;
  const n = p + 3 + nLines * 3;
  const params = unpackParams(v, p, nLines);
  const g = new Float64Array(n);
  const H = wantHessian ? new Float64Array(n * n) : null;
  let f = 0;
  const nz: number[] = [];
  const Ju = [new Float64Array(6), new Float64Array(6)]; // d u_k / d [a1,a2,a3] (same for d_l)
  for (const r of rows) {
    const { lo, hi } = r.label;
    if (lo === 0 && hi === 3) continue;
    const wt = r.weight ?? 1;
    const x = r.x;
    const eta = linearPredictor(params.w, x);
    const li = r.lineIdx;
    const db = li * 3;
    const e2 = Math.exp(params.a[1] + params.d[db + 1]!);
    const e3 = Math.exp(params.a[2] + params.d[db + 2]!);
    const t1 = params.a[0] + params.d[db]!;
    const tau = [t1, t1 + e2, t1 + e2 + e3];
    const u = [eta - tau[0]!, eta - tau[1]!, eta - tau[2]!];
    f -= wt * rowLogLik(u, r.label);

    // Active cut scores: index ka (k = lo, contributes +A) and kb (k = hi + 1, contributes -B).
    const ks: number[] = [];
    const lk: number[] = []; // d loglik / d u_k
    const h2 = [0, 0, 0]; // [aa, bb, ab]
    const A = lo > 0 ? sigmoid(u[lo - 1]!) : 1;
    const B = hi < 3 ? sigmoid(u[hi]!) : 0;
    const L = lo > 0 && hi < 3 ? Math.exp(rowLogLik(u, r.label)) : A - B;
    const Ls = Math.max(L, 1e-300);
    if (lo > 0) {
      const A1 = A * (1 - A);
      const A2 = A1 * (1 - 2 * A);
      ks.push(lo - 1);
      lk.push(A1 / Ls);
      h2[0] = A2 / Ls - (A1 / Ls) ** 2;
    }
    if (hi < 3) {
      const B1 = B * (1 - B);
      const B2 = B1 * (1 - 2 * B);
      ks.push(hi);
      lk.push(-B1 / Ls);
      h2[1] = -B2 / Ls - (B1 / Ls) ** 2;
      if (lo > 0) h2[2] = (A * (1 - A) * B1) / (Ls * Ls);
    }
    // Jacobian of u_k w.r.t. local threshold params [a1,a2,a3]: u_k = eta - tau_k.
    const dtau = (k: number, out: Float64Array) => {
      out.fill(0);
      out[0] = -1;
      if (k >= 1) out[1] = -e2;
      if (k >= 2) out[2] = -e3;
    };
    for (let j = 0; j < ks.length; j++) dtau(ks[j]!, Ju[j]!);

    nz.length = 0;
    for (let i = 0; i < p; i++) if (x[i] !== 0) nz.push(i);
    const phiIdx = (j: number) => (j < 3 ? p + j : p + 3 + db + (j - 3));

    // Gradient of -loglik.
    for (let j = 0; j < ks.length; j++) {
      const c = -wt * lk[j]!;
      for (const i of nz) g[i]! += c * x[i]!;
      for (let q = 0; q < 3; q++) {
        const jv = Ju[j]![q]!;
        if (jv === 0) continue;
        g[phiIdx(q)]! += c * jv;
        g[phiIdx(q + 3)]! += c * jv;
      }
    }
    if (!H) continue;
    // Hessian of -loglik: -(sum_{jj'} l_{jj'} J_j J_j'^T + sum_j l_j d2u_j).
    const hm = (j: number, jj: number) => (j === jj ? h2[ks.length === 2 ? j : lo > 0 ? 0 : 1]! : h2[2]!);
    // Local Jacobian including w: J_j = [x, Ju_j (a), Ju_j (d)].
    let cww = 0;
    const cwp = new Float64Array(6);
    const cpp = new Float64Array(36);
    for (let j = 0; j < ks.length; j++) {
      for (let jj = 0; jj < ks.length; jj++) {
        const h = -wt * hm(j, jj);
        cww += h;
        for (let q = 0; q < 6; q++) {
          const jq = Ju[jj]![q % 3]!;
          cwp[q]! += h * jq;
          for (let r2 = 0; r2 < 6; r2++) cpp[q * 6 + r2]! += h * Ju[j]![q % 3]! * Ju[jj]![r2 % 3]!;
        }
      }
      // Second derivatives of u_k: -d2 tau. d2 tau / d(a2|d2)^2 = e2 (k>=1), d2 tau / d(a3|d3)^2 = e3 (k>=2).
      const k = ks[j]!;
      const c = -wt * lk[j]!;
      const add = (q: number, val: number) => {
        // q in {1,2} indexes a_q; the same value applies to every pair within {a_q, d_q}.
        for (const s1 of [q, q + 3]) for (const s2 of [q, q + 3]) cpp[s1 * 6 + s2]! += c * -val;
      };
      if (k >= 1) add(1, e2);
      if (k >= 2) add(2, e3);
    }
    // Scatter.
    for (let ii = 0; ii < nz.length; ii++) {
      const i = nz[ii]!;
      const xi = x[i]! * cww;
      for (let jj = 0; jj <= ii; jj++) {
        const j = nz[jj]!;
        const val = xi * x[j]!;
        H[i * n + j]! += val;
        if (i !== j) H[j * n + i]! += val;
      }
      for (let q = 0; q < 6; q++) {
        const val = x[i]! * cwp[q]!;
        if (val === 0) continue;
        const pj = phiIdx(q);
        H[i * n + pj]! += val;
        H[pj * n + i]! += val;
      }
    }
    for (let q = 0; q < 6; q++) for (let r2 = 0; r2 < 6; r2++) {
      const val = cpp[q * 6 + r2]!;
      if (val !== 0) H[phiIdx(q) * n + phiIdx(r2)]! += val;
    }
  }
  // Priors.
  for (let i = 0; i < p; i++) {
    const sd = typeof prior.sigma === "number" ? prior.sigma : prior.sigma[i]!;
    const prec = 1 / (sd * sd);
    const dv = v[i]! - prior.w[i]!;
    f += 0.5 * prec * dv * dv;
    g[i]! += prec * dv;
    if (H) H[i * n + i]! += prec;
  }
  for (let q = 0; q < 3; q++) {
    const prec = 1 / (prior.s * prior.s);
    const dv = v[p + q]! - prior.a[q]!;
    f += 0.5 * prec * dv * dv;
    g[p + q]! += prec * dv;
    if (H) H[(p + q) * n + p + q]! += prec;
  }
  for (let i = p + 3; i < n; i++) {
    const prec = 1 / (prior.tau * prior.tau);
    f += 0.5 * prec * v[i]! * v[i]!;
    g[i]! += prec * v[i]!;
    if (H) H[i * n + i]! += prec;
  }
  return { f, g, H };
}

/** MAP fit: Newton-Raphson with backtracking line search, Cholesky solve with jitter / damping. */
export function fitOrdinal(rows: readonly OrdinalRow[], prior: OrdinalPrior, nLines: number, opts: FitOptions = {}): FitResult {
  const p = prior.w.length;
  const maxIter = opts.maxIter ?? 50;
  const tol = opts.tol ?? 1e-6;
  const init = opts.init ?? { w: Float64Array.from(prior.w), a: [...prior.a] as [number, number, number], d: new Float64Array(nLines * 3) };
  let v = packParams(init);
  const n = v.length;
  let cur = objective(v, rows, prior, nLines, true);
  let it = 0;
  let gradNorm = Infinity;
  for (; it < maxIter; it++) {
    gradNorm = 0;
    for (let i = 0; i < n; i++) gradNorm = Math.max(gradNorm, Math.abs(cur.g[i]!));
    if (gradNorm < tol) break;
    const negG = cur.g.map((x) => -x);
    let step: Float64Array | null = null;
    for (let damp = 1e-6; damp < 1e6 && !step; damp *= 100) step = choleskySolve(cur.H!, negG, n, damp);
    if (!step) step = negG; // gradient descent as a last resort
    let gd = 0;
    for (let i = 0; i < n; i++) gd += cur.g[i]! * step[i]!;
    if (gd >= 0) {
      step = negG;
      gd = -negG.reduce((s, x) => s + x * x, 0);
    }
    // Newton decrement: the predicted decrease is negligible relative to the objective.
    if (-gd / 2 < 1e-9 * Math.max(1, Math.abs(cur.f))) break;
    let t = 1;
    let next: Float64Array | null = null;
    let nextObj = cur;
    for (let ls = 0; ls < 40; ls++) {
      const cand = new Float64Array(n);
      for (let i = 0; i < n; i++) cand[i] = v[i]! + t * step[i]!;
      const o = objective(cand, rows, prior, nLines, false);
      if (Number.isFinite(o.f) && o.f <= cur.f + 1e-4 * t * gd) {
        next = cand;
        nextObj = o;
        break;
      }
      t *= 0.5;
    }
    if (!next) break; // no progress possible
    const df = cur.f - nextObj.f;
    v = next;
    cur = objective(v, rows, prior, nLines, true);
    if (df >= 0 && df < 1e-12 * Math.max(1, Math.abs(cur.f))) {
      it++;
      break;
    }
  }
  gradNorm = 0;
  for (let i = 0; i < n; i++) gradNorm = Math.max(gradNorm, Math.abs(cur.g[i]!));
  return { params: unpackParams(v, p, nLines), iterations: it, converged: gradNorm < Math.max(tol, 1e-3), gradNorm, objective: cur.f };
}
