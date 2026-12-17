import { HeartbeatThinner, type LineObservation, type NoticeObservation, type TrainObservation, type WeatherObservation } from "../history/types.js";
import type { ShinkansenLineId as LineId } from "../types.js";
import { isShinkansenLine } from "../types.js";
import { CENSORED_SOURCES, TRAIN_DATA_LINES } from "./routePoints.js";
import { MIN_MS } from "./time.js";
import type { HistoryReader, OrdinalClass, OrdinalLabel } from "./types.js";

/**
 * Labels for "trains on line L around departure time t". This file and dataset.ts are the only ML code
 * that touches history row shapes (backend/src/history/types.ts).
 *
 * Reconciled with the real recorder: line rows are written on change plus an hourly heartbeat (not every
 * pass), so the state at time s is the last row at or before s, and the recorder counts as "down" when
 * two consecutive rows are more than MAX_GAP_MIN apart (heartbeat 60 min + one pass + slack).
 */
export const MAX_GAP_MIN = 75;
export const LABEL_WINDOW_BEFORE_MIN = 5;
export const LABEL_WINDOW_MIN = 30;
/** Train rows are written on change plus a 30-min heartbeat: look back this far for a run's state. */
export const TRAIN_LOOKBACK_MIN = 30;
/** Minimum distinct train runs for a per-train (exact) label. */
export const MIN_TRAIN_RUNS = 3;

/** History rows in memory, per line, sorted by time (ms). */
export interface HistorySlice {
  lines: Map<LineId, { t: number; row: LineObservation }[]>;
  trains: Map<LineId, { t: number; row: TrainObservation }[]>;
  weather: WeatherObservation[];
  notices: Map<LineId, { t: number; row: NoticeObservation }[]>;
}

export function emptySlice(): HistorySlice {
  return { lines: new Map(), trains: new Map(), weather: [], notices: new Map() };
}

function push<T>(m: Map<LineId, { t: number; row: T }[]>, line: LineId, t: number, row: T) {
  const list = m.get(line);
  if (list) list.push({ t, row });
  else m.set(line, [{ t, row }]);
}

export function sliceFromRows(rows: {
  lines?: readonly LineObservation[];
  trains?: readonly TrainObservation[];
  weather?: readonly WeatherObservation[];
  notices?: readonly NoticeObservation[];
}): HistorySlice {
  const s = emptySlice();
  // The model covers Shinkansen lines only; commuter-line history is skipped.
  for (const r of rows.lines ?? []) if (isShinkansenLine(r.line)) push(s.lines, r.line, Date.parse(r.observedAt), r);
  for (const r of rows.trains ?? []) if (isShinkansenLine(r.line)) push(s.trains, r.line, Date.parse(r.observedAt), r);
  for (const r of rows.notices ?? []) if (isShinkansenLine(r.line)) push(s.notices, r.line, Date.parse(r.observedAt), r);
  s.weather = [...(rows.weather ?? [])];
  sortSlice(s);
  return s;
}

export function sortSlice(s: HistorySlice): void {
  for (const m of [s.lines, s.trains, s.notices] as Map<LineId, { t: number }[]>[]) for (const list of m.values()) list.sort((a, b) => a.t - b.t);
}

/** Stream a time range from the store into memory, capped at maxRows per table type. */
export async function loadSlice(store: HistoryReader, from: Date, to: Date, maxRows = 400_000): Promise<HistorySlice> {
  const s = emptySlice();
  const counts = { line: 0, train: 0, weather: 0, notice: 0 };
  // Every-pass line rows (wave 1 recorder) are thinned to one unchanged row per 15 min and line.
  const thin = new HeartbeatThinner(15 * MIN_MS);
  for await (const rec of store.iterate({ from, to })) {
    if (rec.type === "weather") {
      if (counts.weather++ < maxRows) s.weather.push(rec.row);
      continue;
    }
    const line = rec.row.line;
    if (!isShinkansenLine(line)) continue; // the model covers Shinkansen lines only
    if (rec.type === "line" && !thin.keep(rec.row)) continue;
    if (counts[rec.type]++ >= maxRows) continue;
    if (rec.type === "line") push(s.lines, line, Date.parse(rec.row.observedAt), rec.row);
    else if (rec.type === "train") push(s.trains, line, Date.parse(rec.row.observedAt), rec.row);
    else push(s.notices, line, Date.parse(rec.row.observedAt), rec.row);
  }
  sortSlice(s);
  return s;
}

/** Index of the last element with t <= at, or -1. */
export function lastAtOrBefore(list: readonly { t: number }[], at: number): number {
  let lo = 0;
  let hi = list.length - 1;
  let ans = -1;
  while (lo <= hi) {
    const mid = (lo + hi) >> 1;
    if (list[mid]!.t <= at) {
      ans = mid;
      lo = mid + 1;
    } else hi = mid - 1;
  }
  return ans;
}

export function classOfDelay(minutes: number): OrdinalClass {
  if (minutes >= 30) return 3;
  if (minutes >= 15) return 2;
  if (minutes >= 10) return 1;
  return 0;
}

/** What one line row says about the class (null: unknown state). */
export function intervalOfLineRow(row: Pick<LineObservation, "kind" | "delayMinutes" | "source">): OrdinalLabel | null {
  const censored = CENSORED_SOURCES.has(row.source);
  switch (row.kind) {
    case "unknown":
      return null;
    case "suspended":
      return { lo: 3, hi: 3 };
    case "normal":
    case "notice":
      return censored ? { lo: 0, hi: 2 } : { lo: 0, hi: 0 };
    case "delayed": {
      if (row.delayMinutes !== null) {
        const c = classOfDelay(row.delayMinutes);
        return { lo: c, hi: c };
      }
      return censored ? { lo: 3, hi: 3 } : { lo: 1, hi: 3 };
    }
  }
}

function median(xs: number[]): number {
  const s = [...xs].sort((a, b) => a - b);
  const m = s.length >> 1;
  return s.length % 2 ? s[m]! : (s[m - 1]! + s[m]!) / 2;
}

/**
 * Label for (line, t) from in-memory history. null when the recorder was down (gap > MAX_GAP_MIN) or a row
 * in the window is `unknown`: missing data is never treated as "normal".
 */
export function labelFromSlice(slice: HistorySlice, line: LineId, t: number): OrdinalLabel | null {
  const rows = slice.lines.get(line);
  if (!rows?.length) return null;
  const start = t - LABEL_WINDOW_BEFORE_MIN * MIN_MS;
  const end = t + LABEL_WINDOW_MIN * MIN_MS;
  const first = lastAtOrBefore(rows, start);
  if (first < 0) return null;
  let lo: OrdinalClass = 0;
  let hi: OrdinalClass = 0;
  let prevT = rows[first]!.t;
  let suspended = false;
  for (let i = first; i < rows.length && rows[i]!.t <= end; i++) {
    const r = rows[i]!;
    if (r.t - prevT > MAX_GAP_MIN * MIN_MS) return null;
    prevT = r.t;
    const iv = intervalOfLineRow(r.row);
    if (!iv) return null;
    if (iv.lo === 3) suspended = true;
    lo = Math.max(lo, iv.lo) as OrdinalClass;
    hi = Math.max(hi, iv.hi) as OrdinalClass;
  }
  if (end - prevT > MAX_GAP_MIN * MIN_MS) return null;
  if (!suspended && TRAIN_DATA_LINES.has(line)) {
    const trains = slice.trains.get(line);
    if (trains?.length) {
      // Each run's state at the end of the window: its latest row in [t - lookback, end].
      const latest = new Map<string, { t: number; delay: number }>();
      const from = t - TRAIN_LOOKBACK_MIN * MIN_MS;
      for (let i = Math.max(0, lastAtOrBefore(trains, from)); i < trains.length && trains[i]!.t <= end; i++) {
        const { t: at, row } = trains[i]!;
        if (at < from) continue;
        const k = `${row.serviceDate}|${row.direction}|${row.trainType}|${row.trainNumber}`;
        const prev = latest.get(k);
        if (!prev || prev.t <= at) latest.set(k, { t: at, delay: row.delayMinutes });
      }
      if (latest.size >= MIN_TRAIN_RUNS) {
        const c = classOfDelay(median([...latest.values()].map((v) => v.delay)));
        return { lo: c, hi: c };
      }
    }
  }
  return { lo, hi };
}

/** Label for (line, t) straight from the store (reads a few hours around t). */
export async function labelAt(store: HistoryReader, line: LineId, t: Date): Promise<OrdinalLabel | null> {
  const from = new Date(t.getTime() - (MAX_GAP_MIN + LABEL_WINDOW_BEFORE_MIN + 5) * MIN_MS);
  const to = new Date(t.getTime() + (LABEL_WINDOW_MIN + 1) * MIN_MS);
  const [lines, trains] = await Promise.all([
    store.queryLines({ from, to, line, limit: 5000 }),
    TRAIN_DATA_LINES.has(line) ? store.queryTrains({ from, to, line, limit: 20_000 }) : Promise.resolve([]),
  ]);
  return labelFromSlice(sliceFromRows({ lines, trains }), line, t.getTime());
}

/** Is threshold k (1..3) determined by the label, and if so is it exceeded? */
export function exceeds(label: OrdinalLabel, k: 1 | 2 | 3): 0 | 1 | null {
  if (label.lo >= k) return 1;
  if (label.hi < k) return 0;
  return null;
}
