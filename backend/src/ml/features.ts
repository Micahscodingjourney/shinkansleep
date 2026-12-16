import { SHINKANSEN_LINES as LINES, type ShinkansenLineId as LineId, type LineStatusKind } from "../types.js";
import { isHoliday, isHolidayEve, isPeakTravel } from "./calendar.js";
import { SNOW_BELT } from "./routePoints.js";
import { HOUR_MS, jst } from "./time.js";
import {
  EXTREME_COLD_C, HEAVY_RAIN_MMH, HEAVY_SNOW_12H_CM, HEAVY_SNOW_CMH, STORM_WIND_MS, STRONG_WIND_MS, type WeatherSummary,
} from "./weatherSummary.js";

/** The line's own state at prediction time (nowcast only). */
export interface LineState {
  kind: LineStatusKind;
  delayMinutes: number | null;
  /** Minutes since the line was last delayed/suspended (null: not in the last 7 days). 0 when it is now. */
  minutesSinceNonNormal: number | null;
  /** Distinct delayed/suspended episodes on this line in the last 7 days. */
  nonNormalCount7d: number;
  /** A coupled line (shared track / through trains) is delayed or suspended now. */
  coupledDisrupted: boolean;
}

export interface FeatureContext {
  line: LineId;
  /** Departure time being predicted. */
  departureAt: Date;
  /** When the prediction is made (state and horizon are relative to this). */
  asOf: Date;
  weather: WeatherSummary;
  state: LineState | null;
  /** A notice in the last 48 h mentioned a typhoon (台風 / typhoon). */
  typhoonNotice: boolean;
}

/** Beyond this horizon, state features are zeroed (night-before forecasts must not use the current state). */
export const STATE_HORIZON_H = 6;

const STATE = ["state_delayed", "state_suspended", "state_notice", "state_delay", "state_recent", "state_count7d", "state_coupled"] as const;

/** Frozen, versioned feature order: part of the model artifact. Append only and bump FEATURE_VERSION. */
export const FEATURE_VERSION = "f1";
export const FEATURE_NAMES: readonly string[] = Object.freeze([
  ...LINES.map((l) => `line_${l}`),
  "hour_sin", "hour_cos", "peak_early", "peak_morning", "peak_evening",
  "dow_mon", "dow_tue", "dow_wed", "dow_thu", "dow_fri", "dow_sat", "dow_sun",
  "holiday", "holiday_eve", "month_sin", "month_cos", "peak_travel", "winter_snow_belt",
  "w_precip", "w_gust", "w_snow12h", "w_temp_min",
  "heavy_rain", "heavy_snow", "strong_wind", "storm_wind", "extreme_cold", "typhoon_likely", "snow_event",
  ...STATE,
  "log_horizon",
  ...STATE.map((s) => `${s}_x_h`),
]);
export const FEATURE_INDEX: ReadonlyMap<string, number> = new Map(FEATURE_NAMES.map((n, i) => [n, i]));
export const N_FEATURES = FEATURE_NAMES.length;

export function featureIndex(name: string): number {
  const i = FEATURE_INDEX.get(name);
  if (i === undefined) throw new Error(`unknown feature ${name}`);
  return i;
}

const DOW = ["dow_sun", "dow_mon", "dow_tue", "dow_wed", "dow_thu", "dow_fri", "dow_sat"];

/** Weather categories (derived from raw values: categories beat raw values in the Finnish study). */
export function weatherFlags(w: WeatherSummary, typhoonNotice = false) {
  const heavyRain = (w.precipMaxMmH ?? 0) >= HEAVY_RAIN_MMH;
  const heavySnow = (w.snowRateMaxCmH ?? 0) >= HEAVY_SNOW_CMH || (w.snowfall12hCm ?? 0) >= HEAVY_SNOW_12H_CM;
  const strongWind = (w.gustMaxMs ?? 0) >= STRONG_WIND_MS;
  const stormWind = (w.gustMaxMs ?? 0) >= STORM_WIND_MS;
  const extremeCold = w.tempMinC !== null && w.tempMinC <= EXTREME_COLD_C;
  const typhoonLikely = w.stormRainPoints >= 2 || typhoonNotice;
  const snowEvent = heavySnow || (w.snowfall12hCm ?? 0) >= 3;
  return { heavyRain, heavySnow, strongWind, stormWind, extremeCold, typhoonLikely, snowEvent };
}

export function featurize(ctx: FeatureContext): Float64Array {
  const x = new Float64Array(N_FEATURES);
  const set = (name: string, v: number) => {
    x[featureIndex(name)] = v;
  };
  set(`line_${ctx.line}`, 1);
  const p = jst(ctx.departureAt);
  const ang = (2 * Math.PI * p.hourFloat) / 24;
  set("hour_sin", Math.sin(ang));
  set("hour_cos", Math.cos(ang));
  if (p.hourFloat >= 5 && p.hourFloat < 7) set("peak_early", 1);
  if (p.hourFloat >= 7 && p.hourFloat < 9) set("peak_morning", 1);
  if (p.hourFloat >= 17 && p.hourFloat < 20) set("peak_evening", 1);
  set(DOW[p.weekday]!, 1);
  if (isHoliday(ctx.departureAt)) set("holiday", 1);
  if (isHolidayEve(ctx.departureAt)) set("holiday_eve", 1);
  const mang = (2 * Math.PI * (p.month - 1 + (p.day - 1) / 31)) / 12;
  set("month_sin", Math.sin(mang));
  set("month_cos", Math.cos(mang));
  if (isPeakTravel(ctx.departureAt)) set("peak_travel", 1);
  if (SNOW_BELT.has(ctx.line) && (p.month === 12 || p.month <= 2)) set("winter_snow_belt", 1);

  const w = ctx.weather;
  // Raw values scaled to O(1); missing -> 0 (the categories carry most of the signal).
  set("w_precip", Math.min(w.precipMaxMmH ?? 0, 80) / 20);
  set("w_gust", Math.min(w.gustMaxMs ?? 0, 50) / 20);
  set("w_snow12h", Math.min(w.snowfall12hCm ?? 0, 60) / 10);
  set("w_temp_min", w.tempMinC === null ? 0 : Math.max(0, -w.tempMinC) / 10);
  const f = weatherFlags(w, ctx.typhoonNotice);
  if (f.heavyRain) set("heavy_rain", 1);
  if (f.heavySnow) set("heavy_snow", 1);
  if (f.strongWind) set("strong_wind", 1);
  if (f.stormWind) set("storm_wind", 1);
  if (f.extremeCold) set("extreme_cold", 1);
  if (f.typhoonLikely) set("typhoon_likely", 1);
  if (f.snowEvent) set("snow_event", 1);

  const horizonH = Math.max(0, (ctx.departureAt.getTime() - ctx.asOf.getTime()) / HOUR_MS);
  const lh = Math.log1p(horizonH);
  set("log_horizon", lh);
  const s = ctx.state;
  if (s && horizonH <= STATE_HORIZON_H) {
    const vals: Record<(typeof STATE)[number], number> = {
      state_delayed: s.kind === "delayed" ? 1 : 0,
      state_suspended: s.kind === "suspended" ? 1 : 0,
      state_notice: s.kind === "notice" ? 1 : 0,
      state_delay: s.kind === "delayed" || s.kind === "suspended" ? Math.min(s.delayMinutes ?? 30, 120) / 30 : 0,
      // Recency of the last disruption: 1 now, decaying to 0 after about a day.
      state_recent: s.minutesSinceNonNormal === null ? 0 : Math.exp(-s.minutesSinceNonNormal / 360),
      state_count7d: Math.log1p(s.nonNormalCount7d),
      state_coupled: s.coupledDisrupted ? 1 : 0,
    };
    for (const k of STATE) {
      set(k, vals[k]);
      set(`${k}_x_h`, vals[k] * lh);
    }
  }
  return x;
}
