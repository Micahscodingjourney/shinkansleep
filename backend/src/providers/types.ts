import type { LineId, LineStatus } from "../types.js";

export interface StatusProvider {
  /** Short id, used as `source` for synthesized fallbacks. */
  readonly name: string;
  /** Lines this provider is responsible for. */
  readonly lines: readonly LineId[];
  /** When true, a known answer from this provider beats every other provider (used by MOCK_STATUS). */
  readonly authoritative?: boolean;
  /** Fetch current statuses. May return a subset of `lines`. May throw; the aggregator handles it. */
  fetchStatuses(signal?: AbortSignal): Promise<LineStatus[]>;
}

export type FetchLike = (input: string, init?: RequestInit) => Promise<Response>;

export const USER_AGENT = "Shinkansleep/0.1 (status checker)";

/** One running train's delay as reported by an operator (currently JR Central only). */
export interface TrainDelay {
  line: LineId;
  operator: string;
  /** Operator train type code. */
  trainType: string;
  trainName: string | null;
  trainNumber: string;
  /** "up" = towards Tokyo, "down" = away from Tokyo. */
  direction: "up" | "down" | "unknown";
  delayMinutes: number;
  stationId: string | null;
  stationName: string | null;
  position: "at" | "between" | null;
}

export interface TrainSnapshot {
  /** ISO-8601 UTC; when the train data was fetched. */
  fetchedAt: string;
  trains: TrainDelay[];
}

/**
 * Optional capability of a provider: per-train delays from its most recent successful fetch.
 * Read-only side channel for the history recorder; it does not affect line statuses.
 */
export interface TrainDelaySource {
  latestTrains(): TrainSnapshot | null;
}

export function isTrainDelaySource<T>(p: T): p is T & TrainDelaySource {
  return typeof (p as Partial<TrainDelaySource> | null)?.latestTrains === "function";
}
