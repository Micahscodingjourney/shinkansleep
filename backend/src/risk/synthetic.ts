import { gaussian, rng, sigmoid } from "../ml/linalg.js";
import { LINES, type LineId } from "../types.js";
import { dot, features, type TrainingWindow } from "./model.js";
import { LINE_THRESHOLDS } from "./thresholds.js";

/**
 * Synthetic risk data for tests and `npm run eval` (no network, deterministic). Weather per window:
 * gusts lognormal around 11 m/s (a few storms past 25 m/s), rain mostly dry with a heavy tail, snow rare.
 * Labels from a known "true" logistic model, so a fit can be checked against it.
 */
export const SYNTHETIC_TRUE_W: readonly number[] = [-2.7, 1.4, 2.1, 1.6, 0.8, 4.0, 2.6];

export interface SyntheticWeather {
  gustMs: number;
  rainMmH: number;
  snowCmH: number;
}

export function syntheticWeather(r: () => number): SyntheticWeather {
  const storm = r() < 0.06;
  const gustMs = Math.max(2, Math.exp(Math.log(storm ? 21 : 11) + 0.25 * gaussian(r)));
  const wet = r() < 0.3;
  const rainMmH = wet ? Math.min(120, -Math.log(Math.max(1e-9, r())) * (storm ? 18 : 5)) : 0;
  const snowCmH = r() < 0.03 ? -Math.log(Math.max(1e-9, r())) * 1.2 : 0;
  return { gustMs, rainMmH, snowCmH };
}

export function syntheticWindows(opts: { n: number; seed?: number; w?: readonly number[]; lines?: readonly LineId[]; start?: number; stepMs?: number; intercept?: (i: number) => number }): TrainingWindow[] {
  const r = rng(opts.seed ?? 1);
  const lines = opts.lines ?? LINES;
  const w = [...(opts.w ?? SYNTHETIC_TRUE_W)];
  const t0 = opts.start ?? Date.UTC(2026, 6, 1);
  const step = opts.stepMs ?? 6 * 3_600_000;
  const out: TrainingWindow[] = [];
  for (let i = 0; i < opts.n; i++) {
    const line = lines[i % lines.length]!;
    const wx = syntheticWeather(r);
    const x = features({ gustMs: wx.gustMs, rainMmH: wx.rainMmH, snowCmH: wx.snowCmH, warningLevel: 0, quake: false }, LINE_THRESHOLDS[line]);
    const wi = opts.intercept ? [opts.intercept(i), ...w.slice(1)] : w;
    out.push({ t: t0 + Math.floor(i / lines.length) * step, x, y: r() < sigmoid(dot(wi, x)) ? 1 : 0 });
  }
  return out;
}
