/**
 * Wave 2 (evening, docs/WAVE2.md §7): the real last connection tonight.
 *
 * A reverse Connection Scan (latest departure that still reaches the destination) over the
 * evening trains of one service day. Live delays are applied conservatively: a delayed train
 * still *leaves* at its scheduled time (the rider must be on the platform by then) but *arrives*
 * late, so a delayed earlier leg can lose its connection and the chain moves to an earlier train.
 * A suspended line's trains are left out. Delays never make the rider leave later.
 *
 * Pure: no I/O, no clock.
 */
import type { TimetableTrain } from "./odpt.js";

/** Minutes to change trains at a station (platform to platform), when the timetable can't say. */
export const DEFAULT_TRANSFER_MIN = 4;
/** Legs at most (guards against odd data). */
export const MAX_LEGS = 5;

export interface PlanLeg {
  line: string;
  from: string;
  to: string;
  /** Service minutes (JST, after-midnight ≥ 1440), scheduled. */
  departs: number;
  arrives: number;
  trainNumber: string | null;
  /** Live delay assumed for this leg's arrival (minutes, ≥ 0). */
  delayMin: number;
}

export interface PlanInput {
  trains: readonly TimetableTrain[];
  from: string;
  to: string;
  /** No leg may depart before this service minute (the rider can't board a train that left). */
  notBefore: number;
  transferMin?: number;
  /** Line → live delay in minutes, applied to arrivals of trains departing in [liveFrom, liveUntil). */
  delays?: ReadonlyMap<string, number>;
  liveFrom?: number;
  liveUntil?: number;
  /** Lines whose trains are left out (suspended). */
  excluded?: ReadonlySet<string>;
}

interface Conn {
  trip: number;
  from: string;
  to: string;
  dep: number;
  arr: number;
  arrLive: number;
  delay: number;
}

interface Reach {
  exit: string;
  arr: number;
  delay: number;
}

/** Stations that appear in any train (to tell "no timetable for this station" from "no connection left"). */
export function stationsIn(trains: readonly TimetableTrain[]): Set<string> {
  const out = new Set<string>();
  for (const t of trains) for (const s of t.stops) out.add(s.station);
  return out;
}

/** The last chain of trains from `from` to `to` departing at or after `notBefore`, or null. */
export function planLastConnection(input: PlanInput): PlanLeg[] | null {
  const { trains, from, to, notBefore } = input;
  if (from === to) return null;
  const transfer = input.transferMin ?? DEFAULT_TRANSFER_MIN;
  const delays = input.delays ?? new Map<string, number>();
  const excluded = input.excluded ?? new Set<string>();
  const liveFrom = input.liveFrom ?? -Infinity;
  const liveUntil = input.liveUntil ?? Infinity;

  const conns: Conn[] = [];
  trains.forEach((t, trip) => {
    if (excluded.has(t.line)) return;
    const lineDelay = Math.max(0, delays.get(t.line) ?? 0);
    for (let i = 0; i + 1 < t.stops.length; i++) {
      const a = t.stops[i]!;
      const b = t.stops[i + 1]!;
      const dep = a.dep ?? a.arr;
      const arr = b.arr ?? b.dep;
      if (dep === null || arr === null || arr < dep || dep < notBefore) continue;
      const delay = dep >= liveFrom && dep < liveUntil ? lineDelay : 0;
      conns.push({ trip, from: a.station, to: b.station, dep, arr, arrLive: arr + delay, delay });
    }
  });
  // Latest departures first; among equal departures, later arrivals first.
  conns.sort((x, y) => y.dep - x.dep || y.arr - x.arr);

  const latest = new Map<string, number>();
  const tripReach = new Map<number, Reach>();
  const pointer = new Map<string, { trip: number; dep: number; reach: Reach }>();

  for (const c of conns) {
    let reach = tripReach.get(c.trip);
    if (!reach) {
      if (c.to === to) {
        reach = { exit: to, arr: c.arr, delay: c.delay };
      } else {
        const next = latest.get(c.to);
        if (next !== undefined && c.arrLive + transfer <= next) reach = { exit: c.to, arr: c.arr, delay: c.delay };
      }
      if (reach) tripReach.set(c.trip, reach);
    }
    if (!reach || c.from === to) continue;
    if ((latest.get(c.from) ?? -Infinity) < c.dep) {
      latest.set(c.from, c.dep);
      pointer.set(c.from, { trip: c.trip, dep: c.dep, reach });
    }
  }

  const legs: PlanLeg[] = [];
  let at = from;
  const seen = new Set<string>();
  while (at !== to) {
    const p = pointer.get(at);
    if (!p || seen.has(at) || legs.length >= MAX_LEGS) return null;
    seen.add(at);
    const train = trains[p.trip]!;
    legs.push({
      line: train.line,
      from: at,
      to: p.reach.exit,
      departs: p.dep,
      arrives: p.reach.arr,
      trainNumber: train.trainNumber,
      delayMin: p.reach.delay,
    });
    at = p.reach.exit;
  }
  return legs.length > 0 ? legs : null;
}
