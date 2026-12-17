import type { LineId, LineStatusKind } from "../types.js";

/**
 * Row types for the delay history. These are the training data for backend/src/ml and the
 * retrieval corpus for backend/src/ai, so keep them flat, typed and documented.
 *
 * Conventions:
 *  - every timestamp is an ISO-8601 UTC string (`2026-12-15T06:05:00.000Z`);
 *  - `observedAt` is when the recorder took the snapshot (one value shared by all rows of a pass);
 *  - unknown numbers are `null`, never `NaN` or `0`;
 *  - `reason` says why a row exists: `"change"` (first sighting or the value changed since the
 *    last stored row) or `"heartbeat"` (unchanged, re-stored periodically so gaps in the data mean
 *    "recorder was down", not "nothing changed").
 */
export type ObservationReason = "change" | "heartbeat";

/** One line's aggregated status (what `/v1/status` returned) at `observedAt`. */
export interface LineObservation {
  observedAt: string;
  line: LineId;
  kind: LineStatusKind;
  /** Integer minutes, or null when the source gave no number. */
  delayMinutes: number | null;
  /** Provider that won the merge: jrcentral, jreast, jrwest, jrkyushu, jrhokkaido, odpt, mock, none. */
  source: string;
  message: string | null;
  /** When the provider data was fetched (may be older than observedAt during provider outages). */
  fetchedAt: string;
  reason: ObservationReason;
}

/** "up" = towards Tokyo (上り, even train numbers), "down" = away from Tokyo (下り, odd numbers). */
export type TrainDirection = "up" | "down" | "unknown";

/** One running train's delay, from JR Central's train_location_info.json. */
export interface TrainObservation {
  observedAt: string;
  /** Japan date (YYYY-MM-DD) of the observation; train numbers repeat daily, so (serviceDate, direction, trainType, trainNumber) identifies a run. */
  serviceDate: string;
  /** Line of the train's current position (a Nozomi changes from tokaido to sanyo at Shin-Osaka). */
  line: LineId;
  /** Data source, currently always "jrcentral". */
  operator: string;
  /** Operator train type code ("6" Nozomi, "1" Hikari, "2" Kodama, "10" Mizuho, "11" Sakura, "12" Tsubame). */
  trainType: string;
  /** English service name inferred from trainType, null when unknown. */
  trainName: string | null;
  trainNumber: string;
  direction: TrainDirection;
  /** Integer minutes late. */
  delayMinutes: number;
  /** Operator station id of the current position, and its English name. */
  stationId: string | null;
  stationName: string | null;
  /** "at" = stopped at / passing stationId; "between" = running between stationId and the next station. */
  position: "at" | "between" | null;
  reason: ObservationReason;
}

/** Current weather at one point along the network (Open-Meteo). */
export interface WeatherObservation {
  observedAt: string;
  /** Location key, e.g. "tokyo". See WEATHER_LOCATIONS in weather/openMeteo.ts. */
  location: string;
  latitude: number;
  longitude: number;
  /** Lines this point is relevant for (for joins in training). */
  lines: LineId[];
  /** Open-Meteo's own timestamp of the "current" values (15-min resolution); null when missing. */
  weatherTime: string | null;
  temperatureC: number | null;
  /** Precipitation over the preceding 15 minutes, mm. */
  precipitationMm: number | null;
  /** Snowfall over the preceding 15 minutes, cm. */
  snowfallCm: number | null;
  windSpeedKmh: number | null;
  windGustsKmh: number | null;
  /** WMO weather code. */
  weatherCode: number | null;
  /** true when the fetch failed or this location was absent; all values are null then. */
  missing: boolean;
  reason: ObservationReason;
}

/**
 * Operator message text, stored once per distinct (line, source, text). This is the corpus for
 * retrieval over past incidents. Numbers inside the text (e.g. "70 trains running") do not make a
 * text "new"; see `normalizeMessage`.
 */
export interface NoticeObservation {
  observedAt: string;
  line: LineId;
  source: string;
  kind: LineStatusKind;
  delayMinutes: number | null;
  message: string;
}

/**
 * Wave 2 hook: one train's position along a line (e.g. from ODPT `odpt:Train` or an operator's train
 * location feed). Nothing records these yet (no `PositionSource` is configured); the table and the store
 * methods exist so wave 2 can switch it on without a migration race.
 */
export interface PositionObservation {
  observedAt: string;
  line: LineId;
  /** Provider id, e.g. "odpt" or "jrcentral". */
  source: string;
  /** Operator train number / id for the run. */
  trainId: string;
  direction: TrainDirection;
  /** Station the train is at or last passed (operator id), and the next one when running between. */
  fromStation: string | null;
  toStation: string | null;
  /** Integer minutes late, null when the feed gives no number. */
  delayMinutes: number | null;
}

/** Crowd report from the app (informational only; official data always wins for the alarm). */
export interface CrowdReport {
  /** Server-assigned UUID. */
  id: string;
  receivedAt: string;
  line: LineId;
  kind: CrowdReportKind;
  station: string | null;
  /** SHA-256 (hex, truncated) of the app's opaque deviceId; the raw id is never stored. */
  deviceHash: string;
}

export const CROWD_REPORT_KINDS = ["not_moving", "slow", "crowded", "resumed"] as const;
export type CrowdReportKind = (typeof CROWD_REPORT_KINDS)[number];

/** Time range + filters for history queries. `from` inclusive, `to` exclusive. */
export interface HistoryQuery {
  from: Date;
  to: Date;
  line?: LineId;
  /** Max rows (oldest first). */
  limit: number;
}

export interface TimeRange {
  from: Date;
  to: Date;
}

/** Tagged row as streamed by `HistoryStore.iterate` and the NDJSON export. */
export type HistoryRecord =
  | { type: "line"; row: LineObservation }
  | { type: "train"; row: TrainObservation }
  | { type: "weather"; row: WeatherObservation }
  | { type: "notice"; row: NoticeObservation };

export type HistoryRecordType = HistoryRecord["type"];

/** Collapse digits and whitespace so "70 trains running" and "71 trains running" count as the same text. */
export function normalizeMessage(message: string | null): string {
  return (message ?? "").replace(/\d+(\.\d+)?/g, "#").replace(/\s+/g, " ").trim();
}

/**
 * Drops "heartbeat" line rows that follow the last kept row of the same line by less than `minSpacingMs`.
 * Since wave 1 the recorder stores every line on every pass; readers that hold long ranges in memory
 * (incident index, retrain, reputation) thin the unchanged rows back to the old hourly-heartbeat density.
 * No state is lost (a heartbeat repeats the previous state) and gaps stay below the 75-min "recorder down"
 * limit as long as minSpacingMs + the pass interval < 75 min. Stateful: feed rows in time order.
 */
export class HeartbeatThinner {
  private readonly last = new Map<string, number>();
  constructor(private readonly minSpacingMs: number) {}
  keep(row: Pick<LineObservation, "line" | "observedAt" | "reason">): boolean {
    const t = Date.parse(row.observedAt);
    const prev = this.last.get(row.line);
    if (row.reason === "heartbeat" && prev !== undefined && t - prev < this.minSpacingMs && t >= prev) return false;
    this.last.set(row.line, t);
    return true;
  }
}
