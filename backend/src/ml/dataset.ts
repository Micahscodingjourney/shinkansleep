import { SHINKANSEN_LINES as LINES, type ShinkansenLineId as LineId } from "../types.js";
import { type FeatureContext, featurize, type LineState } from "./features.js";
import { type HistorySlice, labelFromSlice, lastAtOrBefore, MAX_GAP_MIN } from "./labels.js";
import type { OrdinalRow } from "./ordinal.js";
import { COUPLED, routePoints } from "./routePoints.js";
import { DAY_MS, fromJst, HOUR_MS, jst, MIN_MS } from "./time.js";
import type { OrdinalLabel } from "./types.js";
import { samplesFromLogged, summarizeWeather, type WeatherSample, type WeatherSummary } from "./weatherSummary.js";

export type HorizonKind = "night" | "nowcast";

export interface DatasetRow extends OrdinalRow {
  line: LineId;
  /** Departure (ms). */
  t: number;
  /** Prediction time (ms). */
  asOf: number;
  horizon: HorizonKind;
  label: OrdinalLabel;
}

export const LINE_INDEX: ReadonlyMap<LineId, number> = new Map(LINES.map((l, i) => [l, i]));
export const N_LINES = LINES.length;

const isDisrupted = (k: string) => k === "delayed" || k === "suspended";

/** The line's state at `asOf` from history (null when the recorder was down or nothing is known). */
export function lineStateAt(slice: HistorySlice, line: LineId, asOf: number): LineState | null {
  const rows = slice.lines.get(line);
  if (!rows?.length) return null;
  const i = lastAtOrBefore(rows, asOf);
  if (i < 0 || asOf - rows[i]!.t > MAX_GAP_MIN * MIN_MS) return null;
  const cur = rows[i]!.row;
  if (cur.kind === "unknown") return null;
  // Walk back up to 7 days: episodes (normal -> disrupted transitions) and the last disrupted time.
  const from = asOf - 7 * DAY_MS;
  let count = 0;
  let lastDisruptedEnd: number | null = isDisrupted(cur.kind) ? asOf : null;
  for (let j = i; j >= 0 && rows[j]!.t >= from; j--) {
    const r = rows[j]!;
    const prev = j > 0 ? rows[j - 1]!.row : null;
    if (isDisrupted(r.row.kind) && (!prev || !isDisrupted(prev.kind))) count++;
    if (lastDisruptedEnd === null && isDisrupted(r.row.kind)) lastDisruptedEnd = j + 1 < rows.length ? rows[j + 1]!.t : r.t;
  }
  const coupledDisrupted = COUPLED[line].some((c) => {
    const cr = slice.lines.get(c);
    if (!cr?.length) return false;
    const k = lastAtOrBefore(cr, asOf);
    return k >= 0 && asOf - cr[k]!.t <= MAX_GAP_MIN * MIN_MS && isDisrupted(cr[k]!.row.kind);
  });
  return {
    kind: cur.kind,
    delayMinutes: cur.delayMinutes,
    minutesSinceNonNormal: lastDisruptedEnd === null ? null : Math.max(0, (asOf - lastDisruptedEnd) / MIN_MS),
    nonNormalCount7d: count,
    coupledDisrupted,
  };
}

const TYPHOON = /台風|typhoon/i;

export function typhoonNoticeAt(slice: HistorySlice, line: LineId, asOf: number): boolean {
  const list = slice.notices.get(line);
  if (!list?.length) return false;
  for (let i = lastAtOrBefore(list, asOf); i >= 0 && list[i]!.t >= asOf - 48 * HOUR_MS; i--) {
    if (TYPHOON.test(list[i]!.row.message)) return true;
  }
  return false;
}

/** Departure grid and horizons (JST). */
export const NIGHT_BEFORE_HOUR = 21;
export const NIGHT_DEPARTURES = { fromHour: 5, toHour: 10 };
export const NOWCAST_DEPARTURES = { fromHour: 5, toHour: 22 };
export const NOWCAST_LEADS_MIN = [90, 45, 20] as const;
export const SLOT_MIN = 30;

export interface BuildOptions {
  from: Date;
  to: Date;
  lines?: readonly LineId[];
  /** Keep at most this many rows (deterministic stride subsample). Default 60 000. */
  maxRows?: number;
  horizons?: readonly HorizonKind[];
}

/** Weather samples grouped per line (logged weather is the "forecast" proxy in training: see AI.md 3.2). */
function weatherIndex(slice: HistorySlice) {
  const samples = samplesFromLogged(slice.weather).sort((a, b) => a.time - b.time);
  return samples;
}

function weatherAt(samples: readonly WeatherSample[], times: Float64Array, line: LineId, t: number): WeatherSummary {
  // Window [t - 12h, t + 15 min]: binary search on time.
  const lo = lowerBound(times, t - 12 * HOUR_MS);
  const hi = lowerBound(times, t + 15 * MIN_MS + 1);
  const locs = new Set(routePoints(line).map((p) => p.key));
  return summarizeWeather(samples.slice(lo, hi), t, locs);
}

function lowerBound(a: Float64Array, x: number): number {
  let lo = 0;
  let hi = a.length;
  while (lo < hi) {
    const m = (lo + hi) >> 1;
    if (a[m]! < x) lo = m + 1;
    else hi = m;
  }
  return lo;
}

/** Feature context for a (line, departure, asOf) from history (training/backtest). */
export function contextFromSlice(
  slice: HistorySlice,
  line: LineId,
  t: number,
  asOf: number,
  weather: { samples: readonly WeatherSample[]; times: Float64Array },
): FeatureContext {
  return {
    line,
    departureAt: new Date(t),
    asOf: new Date(asOf),
    weather: weatherAt(weather.samples, weather.times, line, t),
    state: lineStateAt(slice, line, asOf),
    typhoonNotice: typhoonNoticeAt(slice, line, asOf),
  };
}

/**
 * Training rows: for each Japan day in [from, to), each line and each departure slot, the night-before
 * prediction (asOf 21:00 JST the previous evening, departures 05:00-10:00) and nowcasts (T-90/45/20 for
 * departures 05:00-22:00). Rows without a label (recorder down, unknown) are skipped.
 */
export function buildDataset(slice: HistorySlice, opts: BuildOptions): DatasetRow[] {
  const lines = opts.lines ?? LINES;
  const horizons = new Set(opts.horizons ?? ["night", "nowcast"]);
  const samples = weatherIndex(slice);
  const weather = { samples, times: Float64Array.from(samples.map((s) => s.time)) };
  const out: DatasetRow[] = [];
  const startDay = jst(opts.from);
  let day = fromJst(startDay.year, startDay.month, startDay.day).getTime();
  const labelCache = new Map<string, OrdinalLabel | null>();
  for (; day < opts.to.getTime(); day += DAY_MS) {
    for (const line of lines) {
      const lineIdx = LINE_INDEX.get(line)!;
      const add = (t: number, asOf: number, horizon: HorizonKind) => {
        if (t < opts.from.getTime() || t >= opts.to.getTime()) return;
        const key = `${line}|${t}`;
        let label = labelCache.get(key);
        if (label === undefined) {
          label = labelFromSlice(slice, line, t);
          labelCache.set(key, label);
        }
        if (!label) return;
        const x = featurize(contextFromSlice(slice, line, t, asOf, weather));
        out.push({ x, lineIdx, label, line, t, asOf, horizon });
      };
      if (horizons.has("night")) {
        const asOf = day - DAY_MS + NIGHT_BEFORE_HOUR * HOUR_MS;
        for (let m = NIGHT_DEPARTURES.fromHour * 60; m <= NIGHT_DEPARTURES.toHour * 60; m += SLOT_MIN) add(day + m * MIN_MS, asOf, "night");
      }
      if (horizons.has("nowcast")) {
        for (let m = NOWCAST_DEPARTURES.fromHour * 60; m <= NOWCAST_DEPARTURES.toHour * 60; m += SLOT_MIN) {
          const t = day + m * MIN_MS;
          for (const lead of NOWCAST_LEADS_MIN) add(t, t - lead * MIN_MS, "nowcast");
        }
      }
    }
  }
  const maxRows = opts.maxRows ?? 60_000;
  if (out.length <= maxRows) return out;
  // Deterministic stride subsample (keeps time order; reweights so totals stay comparable).
  const stride = out.length / maxRows;
  const kept: DatasetRow[] = [];
  for (let i = 0; i < maxRows; i++) {
    const r = out[Math.floor(i * stride)]!;
    kept.push({ ...r, weight: stride });
  }
  return kept;
}
