import type { HistoryStore } from "../history/store.js";
import type { ShinkansenLineId as LineId } from "../types.js";

/** Ordinal delay class for "trains on line L around time t". 0: < 10 min, 1: 10-14, 2: 15-29, 3: >= 30 or suspended. */
export type OrdinalClass = 0 | 1 | 2 | 3;

/** Interval-censored label: the true class lies in [lo, hi]. Exact label => lo === hi. */
export interface OrdinalLabel {
  lo: OrdinalClass;
  hi: OrdinalClass;
}

/** Thresholds in minutes for the exceedance probabilities P(Y >= k), k = 1, 2, 3. */
export const THRESHOLD_MINUTES = [10, 15, 30] as const;
export type ThresholdMinutes = (typeof THRESHOLD_MINUTES)[number];

/** Read side of the history agent's HistoryStore (the only part ml/ and ai/ touch). */
export type HistoryReader = Pick<HistoryStore, "queryLines" | "queryTrains" | "queryWeather" | "queryNotices" | "iterate">;

export interface ThresholdForecast {
  /** 30 also covers suspension. */
  minutes: ThresholdMinutes;
  /** Calibrated probability, 0..1, rounded to 0.01. */
  p: number;
  /** Venn-Abers [p0, p1] (model) or a pseudo-count interval (prior). */
  interval: [number, number];
  /** false when the line's source cannot show this threshold (JR East / JR Hokkaido only report 30+). */
  observable: boolean;
}

export interface ForecastDriver {
  feature: string;
  direction: "up" | "down";
  text: string;
  textJa: string;
}

export interface DelayForecast {
  line: LineId;
  departureAt: string;
  generatedAt: string;
  horizonMinutes: number;
  /** Ascending minutes. */
  thresholds: ThresholdForecast[];
  /** At most 3. */
  drivers: ForecastDriver[];
  source: "model" | "prior";
  modelVersion: string;
  trainedThrough: string | null;
}
