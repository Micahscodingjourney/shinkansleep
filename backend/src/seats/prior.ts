/**
 * Prior seat odds for Tokyo subway cars, from public data only (docs/WAVE2.md §6, docs/AI.md §0 row 15).
 *
 *  1. Station flows: a gravity model over the ODPT passenger survey. Each station boards half its
 *     daily journeys; trips go to every other station on the line in proportion to its journeys.
 *     That gives the load on every segment, the boardings and alightings per station and direction.
 *  2. Time of day: the segment loads are scaled to the line's peak-hour congestion (share of
 *     nominal capacity) by a weekday/holiday load curve and a direction factor (towards the
 *     line's busiest interior station is "inbound": heavy in the morning, light in the evening).
 *  3. Car position: cars that stop by stairs, exits and transfers at busy stations carry more
 *     people (`odpt:StationFacility`); with no facility data the end cars get a small discount.
 *  4. Seat odds: at boarding, freed seats / (people standing + boarding); then seats freed over
 *     the next stops (up to 3, never past the destination) for those still standing.
 *
 * Every constant is documented here; the posterior (model.ts) corrects them with rider reports.
 */
import type { LineId } from "../types.js";
import type { DayType, LineSeatData, PlatformSpot } from "./types.js";

/** Seats as a share of a Tokyo commuter car's nominal capacity (e.g. 51-54 seats of 140-150 places). */
export const SEAT_SHARE = 0.36;

/**
 * Peak-hour congestion at the busiest segment (1.0 = nominal capacity, 混雑率 100%). Approximate,
 * from the MLIT yearly congestion survey since 2022, where Tokyo subway lines sit around 120-160%.
 */
export const PEAK_CONGESTION: Partial<Record<LineId, number>> = {
  metroTozai: 1.45,
  metroHibiya: 1.3,
  metroChiyoda: 1.3,
  metroGinza: 1.3,
  metroMarunouchi: 1.3,
  metroYurakucho: 1.3,
  metroHanzomon: 1.3,
  metroNamboku: 1.25,
  metroFukutoshin: 1.3,
  toeiAsakusa: 1.25,
  toeiMita: 1.3,
  toeiShinjuku: 1.4,
  toeiOedo: 1.35,
};
export const DEFAULT_PEAK_CONGESTION = 1.3;

/** Load in the peak direction by hour (JST), as a share of the weekday 8 o'clock peak. */
export const LOAD_CURVE: Record<DayType, readonly number[]> = {
  //         0     1    2  3  4  5     6     7     8    9     10    11    12    13    14    15    16    17    18    19    20    21    22    23
  weekday: [0.2, 0.1, 0, 0, 0, 0.25, 0.55, 0.85, 1.0, 0.7, 0.45, 0.4, 0.42, 0.42, 0.4, 0.42, 0.5, 0.65, 0.7, 0.62, 0.52, 0.48, 0.45, 0.35],
  holiday: [0.25, 0.1, 0, 0, 0, 0.15, 0.25, 0.32, 0.4, 0.48, 0.55, 0.6, 0.6, 0.6, 0.6, 0.6, 0.6, 0.58, 0.55, 0.5, 0.45, 0.42, 0.38, 0.3],
};

/** Off-peak direction factor: weekday mornings (6-9) inbound is heavy, evenings (17-20) outbound. */
export function directionFactor(hour: number, day: DayType, inbound: boolean): number {
  if (day === "weekday" && hour >= 6 && hour <= 9) return inbound ? 1 : 0.45;
  if (day === "weekday" && hour >= 17 && hour <= 20) return inbound ? 0.6 : 1;
  return 0.85;
}

export type Direction = "asc" | "desc";

/** Gravity flows along a line. Index i is the station's position; arrays are per station. */
export interface LineFlows {
  /** Load on the segment leaving station i in each direction (daily people). */
  depart: Record<Direction, number[]>;
  /** Boardings / alightings at station i per direction. */
  board: Record<Direction, number[]>;
  alight: Record<Direction, number[]>;
  /** Largest segment load in either direction (for normalising). */
  maxLoad: number;
  /**
   * Index of the busiest station away from the termini (terminals are inflated by transfers):
   * the line's business centre. Riding towards it is "inbound".
   */
  centre: number;
}

function median(xs: number[]): number {
  if (xs.length === 0) return 0;
  const s = [...xs].sort((a, b) => a - b);
  const m = s.length >> 1;
  return s.length % 2 ? s[m]! : (s[m - 1]! + s[m]!) / 2;
}

/** Journeys per station index; stations missing from the survey get the line median (or 1). */
export function stationWeights(data: LineSeatData): number[] {
  const known = data.stations.map((s) => data.journeys[s.key]).filter((v): v is number => typeof v === "number" && v > 0);
  const fill = median(known) || 1;
  return data.stations.map((s) => {
    const v = data.journeys[s.key];
    return typeof v === "number" && v > 0 ? v : fill;
  });
}

export function gravityFlows(weights: number[]): LineFlows {
  const n = weights.length;
  const total = weights.reduce((a, b) => a + b, 0);
  const z = () => new Array<number>(n).fill(0);
  const depart = { asc: z(), desc: z() };
  const board = { asc: z(), desc: z() };
  const alight = { asc: z(), desc: z() };
  for (let o = 0; o < n; o++) {
    const boardings = weights[o]! / 2;
    const others = total - weights[o]!;
    if (others <= 0) continue;
    for (let d = 0; d < n; d++) {
      if (d === o) continue;
      const trips = (boardings * weights[d]!) / others;
      const dir: Direction = d > o ? "asc" : "desc";
      board[dir][o]! += trips;
      alight[dir][d]! += trips;
      if (dir === "asc") for (let i = o; i < d; i++) depart.asc[i]! += trips;
      else for (let i = o; i > d; i--) depart.desc[i]! += trips;
    }
  }
  const maxLoad = Math.max(1e-9, ...depart.asc, ...depart.desc);
  let centre = (n - 1) / 2;
  for (let i = 1, best = -1; i < n - 1; i++) {
    if (weights[i]! > best) {
      best = weights[i]!;
      centre = i;
    }
  }
  return { depart, board, alight, maxLoad, centre };
}

/**
 * How much more (or less) crowded each car is than the train average, mean 1, clamped to
 * [0.75, 1.35] before renormalising. Cars stopping by exits, transfers and lifts at busy stations attract people.
 * `direction` keeps spots for that direction (and spots without one); all spots if none match.
 */
export function carMultipliers(data: LineSeatData, weights: number[], direction: string | null): number[] {
  const n = data.cars;
  const byKey = new Map(data.stations.map((s, i) => [s.key, weights[i]!]));
  let spots: PlatformSpot[] = data.spots.filter((s) => s.car <= n && (direction === null || s.direction === null || s.direction === direction));
  if (spots.length === 0) spots = data.spots.filter((s) => s.car <= n);
  if (spots.length === 0) {
    // No facility data: end cars are a little emptier (furthest from most stairs).
    if (n < 3) return new Array<number>(n).fill(1);
    const middle = 1 + 0.2 / (n - 2);
    return Array.from({ length: n }, (_, i) => (i === 0 || i === n - 1 ? 0.9 : middle));
  }
  const perStation = new Map<string, number>();
  for (const s of spots) perStation.set(s.station, (perStation.get(s.station) ?? 0) + 1);
  const attraction = new Array<number>(n).fill(0);
  for (const s of spots) {
    const pull = 1 + (s.exits.length > 0 ? 1 : 0) + (s.transfers.length > 0 ? 1 : 0) + Math.min(1, s.facilities);
    attraction[s.car - 1]! += ((byKey.get(s.station) ?? 0) * pull) / perStation.get(s.station)!;
  }
  const mean = attraction.reduce((a, b) => a + b, 0) / n;
  if (!(mean > 0)) return new Array<number>(n).fill(1);
  const raw = attraction.map((a) => Math.min(1.35, Math.max(0.75, 0.8 + (0.2 * a) / mean)));
  const rawMean = raw.reduce((a, b) => a + b, 0) / n;
  return raw.map((m) => m / rawMean);
}

export interface SubwayPriorInput {
  data: LineSeatData;
  fromIndex: number;
  toIndex: number;
  hour: number;
  day: DayType;
}

export interface CarPrior {
  car: number;
  /** Prior mean P(seat). */
  mu: number;
  /** Crowding relative to the train average (car multiplier). */
  crowding: number;
  /** Expected occupancy leaving the boarding station, share of capacity. */
  occupancy: number;
}

const clamp = (x: number, lo: number, hi: number) => Math.min(hi, Math.max(lo, x));

/** Seat odds for one car given scaled loads (shares of capacity). Exported for tests. */
export function seatChance(arriving: number, alightShare: number, boarding: number, laterTurnover: number): number {
  const afterAlight = arriving * (1 - alightShare);
  const free = Math.max(0, SEAT_SHARE - Math.min(afterAlight, SEAT_SHARE));
  const competing = Math.max(0, afterAlight - SEAT_SHARE) + boarding;
  const atBoarding = competing <= 1e-9 ? 1 : Math.min(1, free / competing);
  const occupancy = afterAlight + boarding;
  const standing = Math.max(0, occupancy - SEAT_SHARE);
  const freedLater = SEAT_SHARE * clamp(laterTurnover, 0, 1);
  const later = standing <= 1e-9 ? 1 : Math.min(1, freedLater / standing);
  // Seats freed later go to whoever stands closest: count them at 80 %.
  const p = atBoarding + (1 - atBoarding) * later * 0.8;
  return clamp(0.03 + 0.92 * p, 0.03, 0.95);
}

/** Prior seat odds per car for a ride from `fromIndex` to `toIndex` (different stations). */
export function subwayPrior({ data, fromIndex, toIndex, hour, day }: SubwayPriorInput): CarPrior[] {
  const weights = stationWeights(data);
  const flows = gravityFlows(weights);
  const dir: Direction = toIndex > fromIndex ? "asc" : "desc";
  const step = dir === "asc" ? 1 : -1;
  const inbound = dir === "asc" ? fromIndex < flows.centre : fromIndex > flows.centre;
  const peak = PEAK_CONGESTION[data.line] ?? DEFAULT_PEAK_CONGESTION;
  const level = peak * (LOAD_CURVE[day][hour] ?? 0.4) * directionFactor(hour, day, inbound);
  const odptDirection = dir === "asc" ? data.ascending : data.descending;
  const multipliers = carMultipliers(data, weights, odptDirection);

  const prev = fromIndex - step;
  const arrivingRaw = prev >= 0 && prev < weights.length ? flows.depart[dir][prev]! : 0;
  const alightRaw = flows.alight[dir][fromIndex]!;
  const boardRaw = flows.board[dir][fromIndex]!;
  // Turnover over the next stops (at most 3, never past the destination): share of riders leaving.
  let turnover = 0;
  for (let k = 1, j = fromIndex + step; k <= 3 && j !== toIndex && j >= 0 && j < weights.length; k++, j += step) {
    const arrivingAtJ = flows.depart[dir][j - step]!;
    if (arrivingAtJ > 0) turnover += flows.alight[dir][j]! / arrivingAtJ;
  }

  return multipliers.map((m, i) => {
    const scale = (level * m) / flows.maxLoad;
    const arriving = arrivingRaw * scale;
    const alightShare = arrivingRaw > 0 ? Math.min(1, alightRaw / arrivingRaw) : 0;
    const boarding = boardRaw * scale;
    const mu = seatChance(arriving, alightShare, boarding, turnover);
    return { car: i + 1, mu, crowding: m, occupancy: arriving * (1 - alightShare) + boarding };
  });
}
