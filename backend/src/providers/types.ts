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
