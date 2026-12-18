import type { LineId } from "../types.js";

/**
 * Direction of travel relative to the `stations` array of GET /v1/positions/:line:
 * "ascending" moves towards `stations[stations.length - 1]` (on the Yamanote loop: Tokyo → Kanda → Ueno, the
 * inner loop), "descending" towards `stations[0]`. "unknown" when the feed does not say and the train has not
 * moved yet.
 */
export type PositionDirection = "ascending" | "descending" | "unknown";

/** One train on the live line map (docs/WAVE2.md section 2). Station ids are iOS `StationCatalog` ids. */
export interface TrainPosition {
  line: LineId;
  /** Operator train number, e.g. "A0701" (Tokyo Metro), "1234G" (JR East). */
  trainNumber: string;
  direction: PositionDirection;
  /** Station the train is at, or the catalog station it last passed when running between two. */
  fromStation: string;
  /** Next catalog station when running between two; null when the train is at `fromStation`. */
  toStation: string | null;
  /** Seconds late (ODPT `odpt:delay`), null when the feed gives no number. */
  delaySec: number | null;
  /** ISO-8601 UTC time of this position (ODPT `dc:date`). */
  observedAt: string;
}

/** GET /v1/positions/:line */
export interface PositionsResponse {
  line: LineId;
  /** Newest position time on the line, or the fetch time when no train is running. */
  observedAt: string;
  /** "odpt" for Tokyo commuter lines, "jrcentral" for the Tōkaidō/Sanyō Shinkansen. */
  source: "odpt" | "jrcentral";
  trains: TrainPosition[];
  /** Catalog station ids in line order. */
  stations: string[];
}

/**
 * A train as the anomaly detector sees it: the public position plus geometry on the catalog line
 * (fractional station index) and the raw ODPT state used for dwell statistics.
 */
export interface TrackedTrain {
  /** Stable id of the run within a service day: railway + train number. */
  key: string;
  position: TrainPosition;
  /** Fractional index into `stations` (k = at stations[k]; k + 0.5 = between k and k + 1). Loops: [0, n). */
  pos: number;
  /** +1 ascending, -1 descending, 0 unknown. */
  dir: 1 | -1 | 0;
  /** True when the train stands at a station (ODPT toStation null). */
  atStation: boolean;
  /** Raw ODPT state "from|to" (operator station ids), the key of the dwell / run-time statistics. */
  stateKey: string;
  /** Catalog index of the train's destination, when known. */
  destPos: number | null;
  /** At its origin or destination (layover, turn-back): never a stall candidate. */
  terminal: boolean;
}

/** All trains of one line at one fetch. */
export interface LineSnapshot {
  line: LineId;
  /** Server time of the fetch, epoch ms. */
  t: number;
  trains: TrackedTrain[];
}
