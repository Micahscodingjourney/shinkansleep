import type { LineId } from "../../types.js";

/**
 * Foundation-model forecasts for the commuter lines (docs/WAVE2.md section 5, docs/AI.md section 13).
 *
 * A nightly GitHub Actions job (`forecast/`, Python) reads `GET /v1/admin/history-export`, runs a pretrained
 * time-series foundation model zero-shot (Chronos-Bolt small) and posts quantile forecasts of each line's
 * hourly delay series to `POST /v1/admin/foundation-forecast`. No model runs on the server (Render free:
 * 512 MB); the server validates, scores the posted hindcasts against its own history and the empirical
 * prior (the rolling backtest gate), stores the set, and serves it per line only where it won.
 *
 * The forecast quantity is the series in the export: per step, the *observed lower bound* of the worst delay
 * (normal/notice 0, "delayed" without minutes the source's reporting threshold, suspended 60). For commuter
 * lines {L >= 15} is exactly {Y >= 15} (operators report delays from about 15 min), so exceedances at the
 * line's observable edges (15, 30, 60) carry over to the served delay quantity.
 */

export const FOUNDATION_SCHEMA_VERSION = 1;
/** Allowed step sizes (minutes). The job uses 60. */
export const FOUNDATION_STEPS_MIN = [15, 30, 60] as const;
/** The live forecast must cover at least this far ahead of its issue time (WAVE2: "the next 36 h"). */
export const FOUNDATION_MIN_HORIZON_H = 36;
export const FOUNDATION_MAX_HORIZON_H = 48;
/** Hindcasts (rolling-origin backtest forecasts) per upload, and their horizon. */
export const FOUNDATION_MAX_HINDCASTS = 28;
export const FOUNDATION_MAX_HINDCAST_HORIZON_H = 48;
/** A live set may be issued at most this long before it is posted (and 1 h after, for clock skew). */
export const FOUNDATION_MAX_AGE_H = 12;
/** Largest delay value accepted in a quantile (minutes); a suspension is encoded as 60. */
export const FOUNDATION_MAX_VALUE_MIN = 24 * 60;
/** Request body limit for the upload (the app's default is 64 KB). */
export const FOUNDATION_MAX_BODY_BYTES = 2 * 1024 * 1024;
export const FOUNDATION_UPLOAD_PATH = "/v1/admin/foundation-forecast";
export const FOUNDATION_KV_KEY = "ml:foundation:v1";

/** One forecast run: per line, `steps x quantileLevels` values; step k covers [issuedAt + k step, issuedAt + (k+1) step). */
export interface ForecastRun {
  issuedAt: string;
  lines: Partial<Record<LineId, number[][]>>;
}

/** Body of `POST /v1/admin/foundation-forecast` (docs/API.md). */
export interface FoundationUpload {
  schemaVersion: 1;
  /** Model id, e.g. "chronos-bolt-small". Part of `modelVersion`. */
  model: string;
  /** Exact weights revision (Hugging Face commit) when known. */
  modelRevision?: string | null;
  createdAt: string;
  stepMinutes: 15 | 30 | 60;
  /** Strictly increasing, in (0, 1). */
  quantileLevels: number[];
  forecast: ForecastRun;
  /** Rolling-origin backtest: forecasts the same job made from past origins, with history cut at the origin. */
  hindcasts: ForecastRun[];
}

export interface Scores {
  /** Mean censored CRPS (minutes, thresholds 1..90 that the observation decides). */
  crps: number | null;
  /** Mean Brier score for P(delay >= 10) / P(>= 15) over the windows that decide it. */
  brier10: number | null;
  brier15: number | null;
}

export interface LineGate {
  /** Scored windows (each hindcast step with a known history window). */
  n: number;
  /** Windows that decide the 10-min threshold (commuter lines: almost none, "normal" only says < 15). */
  n10: number;
  /** Windows with a delay of 15+ min (the events the Brier score at 15 rests on). */
  events15: number;
  model: Scores;
  prior: Scores;
  useModel: boolean;
  reason: string;
}

export interface FoundationGate {
  evaluatedAt: string;
  hindcasts: number;
  /** Prior used for the comparison. */
  priorVersion: string;
  lines: Partial<Record<LineId, LineGate>>;
}

/** What the server stores (KV / Postgres `kv_store`) and serves from. Hindcasts are not kept. */
export interface StoredFoundationSet {
  schemaVersion: 1;
  model: string;
  modelRevision: string | null;
  modelVersion: string;
  createdAt: string;
  receivedAt: string;
  stepMinutes: number;
  quantileLevels: number[];
  forecast: ForecastRun;
  gate: FoundationGate;
}

/** The hook `DelayDistributionService.base` calls for commuter lines. */
export interface FoundationSource {
  /** Six-bin distribution for (line, at), or null when the line is not served by the model at `at`. */
  bins(line: LineId, at: Date, empirical: readonly number[]): { probs: number[]; modelVersion: string } | null;
}
