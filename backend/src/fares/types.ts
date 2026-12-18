/**
 * Wave 3 (report, docs/WAVE3.md §6): fares and commuter-pass (定期) prices between two catalog stations.
 * JSON shapes of GET /v1/fares (docs/API.md).
 */

/** Commuter-pass (通勤定期) prices in yen for one rider, adult. */
export interface CommuterPassJson {
  oneMonth: number;
  threeMonths: number;
  sixMonths: number;
}

export type FareOperator = "JR-East" | "TokyoMetro" | "Toei" | "Tokyu" | "Keikyu" | "Sotetsu" | "YokohamaMunicipal" | "YokohamaMinatomirai";

export interface FareOptionJson {
  /** Stable id: "jr-east", "tokyo-metro", "toei", "tokyu", ... */
  id: string;
  operator: FareOperator;
  /** App line ids (`ShinkansenLine` raw values) of this operator that serve the trip. */
  lines: string[];
  /** Adult paper-ticket fare, yen. */
  ticketFare: number;
  /** Adult IC-card fare (Suica/PASMO), yen. */
  icFare: number;
  /** Commuter-pass prices, or null when we have no pass table for this operator / fare. */
  commuterPass: CommuterPassJson | null;
  /** Operating kilometres (営業キロ) of the fare route, JR only. */
  distanceKm: number | null;
  /** "odpt": fare from ODPT `odpt:RailwayFare`; "table": our hand-entered table (docs/API.md). */
  source: "odpt" | "table";
  /** True when any number in this option comes from a hand-entered table (the app says "about"). */
  estimate: boolean;
  /** Version of the hand-entered table used, null when none was. */
  tableVersion: string | null;
}

export interface FaresJson {
  from: string;
  to: string;
  /** Cheapest IC fare first. */
  options: FareOptionJson[];
  /** Plain English caveats, e.g. "JR fares are estimates from a fare-band table." */
  notes: string[];
  generatedAt: string;
}

export type FaresResult = { ok: true; body: FaresJson } | { ok: false; error: "unknown_station" | "no_fare" };

/** Rounds down to 10 yen, as operators do for multi-month passes. */
export const floor10 = (yen: number): number => Math.floor(yen / 10) * 10;
