import type { KeyValueStore } from "../history/kv.js";
import { calibratorsFor, type HorizonCalibrators } from "./backtest.js";
import { applyCalibrator, pseudoCountInterval } from "./calibration.js";
import { FEATURE_NAMES, FEATURE_VERSION } from "./features.js";
import { type GbdtModel, predictGbdtLogit } from "./gbdt.js";
import { exceedanceLogits, type OrdinalParams, predictExceedance } from "./ordinal.js";

export interface GateResult {
  passed: boolean;
  reasons: string[];
  checks: Record<string, number | boolean | null>;
}

/** JSON model artifact (< 50 KB for the ordinal model). Feature order is part of the artifact. */
export interface ModelArtifact {
  version: string;
  /** Which model serves predictions when the gate passes. */
  kind: "ordinal" | "gbdt";
  featureVersion: string;
  featureNames: string[];
  w: number[];
  /** Global threshold parameters [a1, a2, a3] (see ordinal.ts). */
  theta: number[];
  /** Line deltas, 10 x 3 row-major in LINES order. */
  delta: number[];
  /** Training means for explanations. */
  featureMeans: number[];
  /** Calibrators per horizon for P(>=10), P(>=15), P(>=30) on the ordinal model's logits. */
  calibrators: HorizonCalibrators;
  /** GBDT challenger (present only when it won the backtest). */
  gbdt?: { models: GbdtModel[]; calibrators: HorizonCalibrators };
  sigma: number;
  nRows: number;
  trainedFrom: string | null;
  trainedThrough: string | null;
  createdAt: string;
  /** Backtest summary used for the ship gate and the regression guard. */
  metrics: Record<string, unknown>;
  shipGate: GateResult;
}

export interface ModelArtifactStore {
  get(): Promise<ModelArtifact | null>;
  put(a: ModelArtifact): Promise<void>;
}

export const ARTIFACT_KEY = "ml:delay:latest";
export const PREVIOUS_ARTIFACT_KEY = "ml:delay:previous";

/** Artifacts in the KV store (Postgres kv_store when DATABASE_URL is set, else memory). Keeps the previous one. */
export class KvModelArtifactStore implements ModelArtifactStore {
  constructor(private readonly kv: KeyValueStore) {}
  async get(): Promise<ModelArtifact | null> {
    const a = await this.kv.get<ModelArtifact>(ARTIFACT_KEY);
    return a && isCompatible(a) ? a : null;
  }
  async put(a: ModelArtifact): Promise<void> {
    const prev = await this.kv.get<ModelArtifact>(ARTIFACT_KEY);
    if (prev) await this.kv.put(PREVIOUS_ARTIFACT_KEY, prev);
    await this.kv.put(ARTIFACT_KEY, a);
  }
}

export class MemoryModelArtifactStore implements ModelArtifactStore {
  private a: ModelArtifact | null = null;
  async get() {
    return this.a;
  }
  async put(a: ModelArtifact) {
    this.a = a;
  }
}

/** An artifact trained on another feature version cannot be served. */
export function isCompatible(a: ModelArtifact): boolean {
  return a.featureVersion === FEATURE_VERSION && a.featureNames.length === FEATURE_NAMES.length && a.featureNames.every((n, i) => n === FEATURE_NAMES[i]);
}

export function artifactParams(a: ModelArtifact): OrdinalParams {
  return { w: Float64Array.from(a.w), a: [a.theta[0]!, a.theta[1]!, a.theta[2]!], d: Float64Array.from(a.delta) };
}

export interface ThresholdProbability {
  p: number;
  interval: [number, number];
}

/** Monotone order across thresholds: P(>=10) >= P(>=15) >= P(>=30). */
export function enforceOrder(ps: ThresholdProbability[]): ThresholdProbability[] {
  const out = ps.map((x) => ({ p: x.p, interval: [...x.interval] as [number, number] }));
  for (let k = out.length - 2; k >= 0; k--) {
    if (out[k]!.p < out[k + 1]!.p) out[k]!.p = out[k + 1]!.p;
    out[k]!.interval[1] = Math.max(out[k]!.interval[1], out[k]!.p);
  }
  return out;
}

/** Calibrated probabilities for the three thresholds from an artifact (ordinal or GBDT). */
export function predictWithArtifact(a: ModelArtifact, x: Float64Array, lineIdx: number, opts: { interval?: boolean } = {}): ThresholdProbability[] {
  if (a.kind === "gbdt" && a.gbdt) {
    const g = a.gbdt;
    return enforceOrder(g.models.map((m, k) => applyCalibrator(calibratorsFor(g.calibrators, x)[k]!, predictGbdtLogit(m, x), opts)));
  }
  const params = artifactParams(a);
  const logits = exceedanceLogits(params, x, lineIdx);
  return enforceOrder(logits.map((s, k) => applyCalibrator(calibratorsFor(a.calibrators, x)[k]!, s, opts)));
}

/** Prior (uncalibrated) predictions with a wide pseudo-count interval. */
export function predictWithParams(params: OrdinalParams, x: Float64Array, lineIdx: number, n0 = 10): ThresholdProbability[] {
  return predictExceedance(params, x, lineIdx).map((p) => ({ p, interval: pseudoCountInterval(p, n0) }));
}
