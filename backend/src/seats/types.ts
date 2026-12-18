import type { LineId } from "../types.js";

/** `GET /v1/seats` answer (docs/WAVE2.md §6, docs/API.md). */
export interface SeatsResponse {
  line: LineId;
  /** Normalized station keys the answer is for. */
  from: string;
  to: string;
  /** ISO-8601 time the odds are for (ride departure). */
  at: string;
  cars: SeatCar[];
  best: { car: number; pSeat: number; reason: string };
  exitCar: { car: number; exitName: string } | null;
  /** "odpt" (ODPT survey + facility prior), "prior" (Shinkansen time-of-day prior); "+crowd" when rider reports moved it. */
  source: string;
  /** Effective (decayed, similarity-weighted) rider reports behind the answer, 1 decimal. */
  reports: number;
  modelVersion: string;
  generatedAt: string;
}

export interface SeatCar {
  car: number;
  /** P(seat within the first stops after boarding), 0..1, 2 decimals. */
  pSeat: number;
  /** The car stops by stairs/escalators to an exit (or a transfer) at the destination. */
  nearExit: boolean;
  /** Short fact-based English note, or null. */
  note: string | null;
}

/** Weekday vs weekend/holiday load curves. */
export type DayType = "weekday" | "holiday";

/** One station on a line, in line order. */
export interface LineStation {
  /** Normalized key (lowercase ascii letters and digits only), e.g. "monzennakacho". */
  key: string;
  /** ODPT station id when known, e.g. "odpt.Station:TokyoMetro.Tozai.MonzenNakacho". */
  odptId: string | null;
  /** Display name (English when ODPT gives it). */
  name: string;
}

/** A platform position at a station for one line/direction (from `odpt:StationFacility`). */
export interface PlatformSpot {
  /** Normalized station key. */
  station: string;
  line: LineId;
  /** ODPT rail direction id, or null when the feed has none. */
  direction: string | null;
  car: number;
  carComposition: number | null;
  /** Exit / surrounding-area names reached from this spot (`odpt:surroundingArea`). */
  exits: string[];
  /** Lines you can change to from this spot (`odpt:transferInformation`). */
  transfers: string[];
  /** Lifts, escalators, stairs near this spot (`odpt:barrierfreeFacility` count). */
  facilities: number;
}

/** Everything the model needs for one commuter line. */
export interface LineSeatData {
  line: LineId;
  stations: LineStation[];
  /** ODPT `odpt:ascendingRailDirection` (index increasing) / descending, when published. */
  ascending: string | null;
  descending: string | null;
  /** Daily passenger journeys per station key (latest survey year; boarding + alighting). */
  journeys: Record<string, number>;
  /** Platform spots on this line. */
  spots: PlatformSpot[];
  /** Cars per train (max `odpt:carComposition` seen; default 10). */
  cars: number;
}
