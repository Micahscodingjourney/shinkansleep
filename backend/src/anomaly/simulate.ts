import { gaussian, rng } from "../ml/linalg.js";
import type { LineSnapshot, TrackedTrain } from "../positions/types.js";
import type { LineId } from "../types.js";
import type { LineShape } from "./detector.js";

/**
 * Synthetic line operation for tests and the backtest (no real position history exists yet).
 *
 * A double-track line with `nStations` stations; trains are dispatched from both ends every `headwaySec`,
 * dwell at stations (lognormal; "busy" stations longer and more variable), run between stations (fixed
 * per-segment base time with noise) and obey a one-train-per-block rule (a train cannot leave a station while
 * the next segment or station ahead is occupied), so ordinary bunching and signal waits appear on their own.
 * Snapshots are taken every ~60 s like the ODPT poll.
 *
 * Events: `stall` (a running train stops for the duration, followers queue behind it), `hold` (dispatch from
 * the origin stops: a headway gap downstream), `busyDwell` (one train dwells long at a busy station: normal
 * operation that must not alarm), `feedGap` (no snapshots).
 */

export type SimEvent =
  | { kind: "stall"; atMin: number; durationMin: number; dir: 1 | -1 }
  | { kind: "hold"; atMin: number; durationMin: number; dir: 1 | -1 }
  | { kind: "busyDwell"; atMin: number; durationSec: number; dir: 1 | -1; station: number }
  | { kind: "feedGap"; atMin: number; durationMin: number };

export interface SimOptions {
  seed: number;
  nStations?: number;
  /** Minutes simulated. */
  durationMin: number;
  /** JST start, e.g. "2026-12-14T07:00:00+09:00". */
  start?: string;
  headwaySec?: number;
  busyStations?: number[];
  events?: SimEvent[];
  pollSec?: number;
  line?: LineId;
}

export interface SimRun {
  shape: LineShape;
  snapshots: LineSnapshot[];
  start: number;
  headwaySec: number;
  /** Disruption intervals (stall/hold) per direction, epoch ms. */
  disruptions: { dir: 1 | -1; from: number; to: number; kind: "stall" | "hold" }[];
}

interface SimTrain {
  id: number;
  dir: 1 | -1;
  /** Current station (dwell) or the station it left (run). */
  at: number;
  state: "dwell" | "run";
  /** Seconds left in the current dwell / run. */
  left: number;
  stalledUntil: number;
  runStarted: number;
  origin: boolean;
}

const STEP_SEC = 5;

export function simulateLine(opts: SimOptions): SimRun {
  const rand = rng(opts.seed);
  const n = opts.nStations ?? 16;
  const headway = opts.headwaySec ?? 180;
  const pollSec = opts.pollSec ?? 60;
  const start = Date.parse(opts.start ?? "2026-12-14T07:00:00+09:00");
  const busy = new Set(opts.busyStations ?? [Math.floor(n / 3), Math.floor((2 * n) / 3)]);
  const stations = Array.from({ length: n }, (_, i) => `sim-${i}`);
  const shape: LineShape = { line: opts.line ?? "metroGinza", stations, loop: false };
  const runBase = Array.from({ length: n - 1 }, () => 90 + rand() * 80);
  const events = opts.events ?? [];
  const disruptions: SimRun["disruptions"] = [];
  for (const e of events) {
    if (e.kind === "stall" || e.kind === "hold") {
      disruptions.push({ dir: e.dir, from: start + e.atMin * 60_000, to: start + (e.atMin + e.durationMin) * 60_000, kind: e.kind });
    }
  }

  // Heavy tails of normal operation: 4% of dwells are 1-2.5 min longer (crowding, doors re-opened), 2% of
  // runs stop 1-2.5 min at a signal. These are normal and must not alarm.
  const dwellTime = (station: number) => {
    const b = busy.has(station);
    const base = Math.min(180, Math.max(15, (b ? 65 : 35) * Math.exp((b ? 0.4 : 0.3) * gaussian(rand))));
    return rand() < 0.04 ? base + 60 + 90 * rand() : base;
  };
  const runTime = (from: number, dir: 1 | -1) =>
    runBase[dir === 1 ? from : from - 1]! * Math.exp(0.07 * gaussian(rand)) + (rand() < 0.02 ? 60 + 90 * rand() : 0);

  const trains: SimTrain[] = [];
  let nextId = 1;
  const nextDispatch: Record<string, number> = { "1": 0, "-1": headway / 2 };
  const pendingBusy = events.filter((e): e is Extract<SimEvent, { kind: "busyDwell" }> => e.kind === "busyDwell").map((e) => ({ ...e, used: false }));
  const pendingStalls = events.filter((e): e is Extract<SimEvent, { kind: "stall" }> => e.kind === "stall").map((e) => ({ ...e, used: false }));

  // Signalling: a train may leave when the platform ahead is free and the train ahead on the same segment
  // left at least 75 s earlier (several blocks per segment).
  const occupiedAhead = (tr: SimTrain, now: number): boolean => {
    const next = tr.at + tr.dir;
    return trains.some(
      (o) => o !== tr && o.dir === tr.dir && ((o.state === "run" && o.at === tr.at && now - o.runStarted < 75_000) || (o.state === "dwell" && o.at === next)),
    );
  };

  const snapshots: LineSnapshot[] = [];
  let nextPoll = 0;
  const totalSec = opts.durationMin * 60;
  for (let s = 0; s <= totalSec; s += STEP_SEC) {
    const now = start + s * 1000;
    const minute = s / 60;
    // dispatch
    for (const dir of [1, -1] as const) {
      const origin = dir === 1 ? 0 : n - 1;
      // A hold keeps the train at the origin (visible, as a terminal layover): downstream sees a headway gap.
      const holdEnd = events.find((e): e is Extract<SimEvent, { kind: "hold" }> => e.kind === "hold" && e.dir === dir && minute >= e.atMin && minute < e.atMin + e.durationMin);
      if (holdEnd) {
        for (const o of trains) if (o.dir === dir && o.at === origin && o.state === "dwell") o.stalledUntil = start + (holdEnd.atMin + holdEnd.durationMin) * 60_000;
      }
      if (s < nextDispatch[String(dir)]!) continue;
      const blocked = trains.some((o) => o.dir === dir && o.at === origin && o.state === "dwell");
      if (!blocked) {
        trains.push({ id: nextId++, dir, at: origin, state: "dwell", left: 60, stalledUntil: 0, runStarted: 0, origin: true });
        nextDispatch[String(dir)] = s + headway * (0.9 + 0.2 * rand());
      }
    }
    // stall events: pick a running train near the middle of the line
    for (const e of pendingStalls) {
      if (e.used || minute < e.atMin) continue;
      const running = trains.filter((t) => t.dir === e.dir && t.state === "run" && t.at > 1 && t.at < n - 2);
      if (!running.length) continue;
      running.sort((a, b) => Math.abs(a.at - n / 2) - Math.abs(b.at - n / 2));
      running[0]!.stalledUntil = start + (e.atMin + e.durationMin) * 60_000;
      e.used = true;
    }
    // move
    for (const tr of [...trains]) {
      if (tr.stalledUntil > now) continue;
      tr.left -= STEP_SEC;
      if (tr.left > 0) continue;
      if (tr.state === "dwell") {
        const last = tr.dir === 1 ? n - 1 : 0;
        if (tr.at === last) {
          trains.splice(trains.indexOf(tr), 1);
          continue;
        }
        if (occupiedAhead(tr, now)) {
          tr.left = STEP_SEC;
          continue;
        }
        tr.state = "run";
        tr.runStarted = now;
        tr.origin = false;
        tr.left = runTime(tr.at, tr.dir);
      } else {
        // No overtaking: wait behind a train still on this segment, or for the platform ahead to clear.
        const next = tr.at + tr.dir;
        const blockedAhead = trains.some(
          (o) => o !== tr && o.dir === tr.dir && ((o.state === "run" && o.at === tr.at && o.runStarted < tr.runStarted) || (o.state === "dwell" && o.at === next)),
        );
        if (blockedAhead) {
          tr.left = STEP_SEC;
          continue;
        }
        tr.at += tr.dir;
        tr.state = "dwell";
        const last = tr.dir === 1 ? n - 1 : 0;
        let dwell = tr.at === last ? 30 : dwellTime(tr.at);
        const ev = pendingBusy.find((e) => !e.used && e.dir === tr.dir && e.station === tr.at && minute >= e.atMin);
        if (ev) {
          ev.used = true;
          dwell = ev.durationSec;
        }
        tr.left = dwell;
      }
    }
    // poll
    if (s >= nextPoll) {
      nextPoll = s + pollSec + (rand() - 0.5) * 6;
      const gap = events.some((e) => e.kind === "feedGap" && minute >= e.atMin && minute < e.atMin + e.durationMin);
      if (!gap) snapshots.push({ line: shape.line, t: now, trains: trains.map((tr) => snapshotTrain(tr, shape, now)) });
    }
  }
  return { shape, snapshots, start, headwaySec: headway, disruptions };
}

function snapshotTrain(tr: SimTrain, shape: LineShape, now: number): TrackedTrain {
  const n = shape.stations.length;
  const atStation = tr.state === "dwell";
  const from = tr.at;
  const to = atStation ? null : tr.at + tr.dir;
  const pos = atStation ? from : from + tr.dir * 0.5;
  const last = tr.dir === 1 ? n - 1 : 0;
  return {
    key: `sim|${tr.id}`,
    position: {
      line: shape.line,
      trainNumber: String(tr.id),
      direction: tr.dir === 1 ? "ascending" : "descending",
      fromStation: shape.stations[from]!,
      toStation: to === null ? null : shape.stations[to]!,
      delaySec: null,
      observedAt: new Date(now).toISOString(),
    },
    pos,
    dir: tr.dir,
    atStation,
    stateKey: `${shape.stations[from]}|${to === null ? "" : shape.stations[to]}`,
    destPos: last,
    terminal: atStation && (tr.origin || from === last),
  };
}
