import type { WeatherObservation } from "../history/types.js";
import { HOUR_MS, MIN_MS } from "./time.js";

/** One weather reading at one point, valid for `durationH` hours ending at `time`. Rates are per hour. */
export interface WeatherSample {
  location: string;
  /** End of the interval (ms). */
  time: number;
  durationH: number;
  precipMmH: number | null;
  snowCmH: number | null;
  gustKmh: number | null;
  tempC: number | null;
}

/** Route weather around a departure time, aggregated over the line's reference points. */
export interface WeatherSummary {
  /** Max hourly precipitation over points in [t - 3 h, t]. */
  precipMaxMmH: number | null;
  /** Max gust over points in [t - 3 h, t], m/s. */
  gustMaxMs: number | null;
  /** Max over points of the snowfall sum in [t - 12 h, t], cm. */
  snowfall12hCm: number | null;
  /** Max hourly snowfall rate over points in [t - 3 h, t], cm/h. */
  snowRateMaxCmH: number | null;
  /** Min temperature over points in [t - 3 h, t], °C. */
  tempMinC: number | null;
  /** Points where heavy rain and storm wind coincide in [t - 3 h, t]. */
  stormRainPoints: number;
  /** Points with any reading in the window. */
  pointsWithData: number;
}

export const EMPTY_WEATHER: WeatherSummary = {
  precipMaxMmH: null, gustMaxMs: null, snowfall12hCm: null, snowRateMaxCmH: null, tempMinC: null, stormRainPoints: 0, pointsWithData: 0,
};

export const HEAVY_RAIN_MMH = 20;
export const STRONG_WIND_MS = 20;
export const STORM_WIND_MS = 25;
export const HEAVY_SNOW_CMH = 3;
export const HEAVY_SNOW_12H_CM = 10;
export const EXTREME_COLD_C = -10;

const maxN = (a: number | null, b: number | null) => (a === null ? b : b === null ? a : Math.max(a, b));
const minN = (a: number | null, b: number | null) => (a === null ? b : b === null ? a : Math.min(a, b));

export function summarizeWeather(samples: readonly WeatherSample[], t: number, locations?: ReadonlySet<string>): WeatherSummary {
  const short = t - 3 * HOUR_MS;
  const long = t - 12 * HOUR_MS;
  const out: WeatherSummary = { ...EMPTY_WEATHER };
  const snowByPoint = new Map<string, number>();
  const stormRain = new Map<string, { storm: boolean; rain: boolean }>();
  const seen = new Set<string>();
  for (const s of samples) {
    if (locations && !locations.has(s.location)) continue;
    if (s.time <= long || s.time > t + 15 * MIN_MS) continue;
    if (s.snowCmH !== null) snowByPoint.set(s.location, (snowByPoint.get(s.location) ?? 0) + s.snowCmH * s.durationH);
    if (s.time <= short) continue;
    seen.add(s.location);
    const gustMs = s.gustKmh === null ? null : s.gustKmh / 3.6;
    out.precipMaxMmH = maxN(out.precipMaxMmH, s.precipMmH);
    out.gustMaxMs = maxN(out.gustMaxMs, gustMs);
    out.snowRateMaxCmH = maxN(out.snowRateMaxCmH, s.snowCmH);
    out.tempMinC = minN(out.tempMinC, s.tempC);
    const sr = stormRain.get(s.location) ?? { storm: false, rain: false };
    if (gustMs !== null && gustMs >= STORM_WIND_MS) sr.storm = true;
    if (s.precipMmH !== null && s.precipMmH >= HEAVY_RAIN_MMH) sr.rain = true;
    stormRain.set(s.location, sr);
  }
  for (const v of snowByPoint.values()) out.snowfall12hCm = maxN(out.snowfall12hCm, v);
  out.stormRainPoints = [...stormRain.values()].filter((v) => v.storm && v.rain).length;
  out.pointsWithData = seen.size;
  return out;
}

/**
 * Logged weather rows are stored only when the 15-min reading changes, so each row is a step that holds
 * until the next row of the same point (at most 60 min, beyond that the recorder was probably down).
 * Expand to 15-min samples with hourly rates (Open-Meteo "current" precipitation/snowfall are 15-min sums).
 */
export function samplesFromLogged(rows: readonly WeatherObservation[]): WeatherSample[] {
  const byLoc = new Map<string, WeatherObservation[]>();
  for (const r of rows) {
    if (r.missing) continue;
    const list = byLoc.get(r.location) ?? [];
    list.push(r);
    byLoc.set(r.location, list);
  }
  const out: WeatherSample[] = [];
  const STEP = 15 * MIN_MS;
  for (const [loc, list] of byLoc) {
    list.sort((a, b) => Date.parse(a.weatherTime ?? a.observedAt) - Date.parse(b.weatherTime ?? b.observedAt));
    for (let i = 0; i < list.length; i++) {
      const r = list[i]!;
      const start = Date.parse(r.weatherTime ?? r.observedAt);
      const nextAt = i + 1 < list.length ? Date.parse(list[i + 1]!.weatherTime ?? list[i + 1]!.observedAt) : start + STEP;
      const until = Math.min(nextAt, start + 4 * STEP);
      for (let at = start; at < until; at += STEP) {
        out.push({
          location: loc,
          time: at,
          durationH: 0.25,
          precipMmH: r.precipitationMm === null ? null : r.precipitationMm * 4,
          snowCmH: r.snowfallCm === null ? null : r.snowfallCm * 4,
          gustKmh: r.windGustsKmh,
          tempC: r.temperatureC,
        });
      }
    }
  }
  return out;
}
