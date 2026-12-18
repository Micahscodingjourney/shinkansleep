import { FORECAST_VARS, parseForecast, type WeatherClient } from "../ml/weatherForecast.js";
import type { WeatherSample } from "../ml/weatherSummary.js";
import { type FetchLike, USER_AGENT } from "../providers/types.js";
import { OPEN_METEO_URL, type WeatherLocation } from "../weather/openMeteo.js";
import { RISK_POINTS } from "./areas.js";

/**
 * Gust, rain and snow forecasts for the risk model: Open-Meteo hourly forecast (same endpoint and parser as
 * ml/weatherForecast.ts) at every risk point in one request, asking for the JMA model (`jma_seamless`:
 * JMA MSM 5 km for the first days, GSM after), cached 30 min, stale copy on failure, never throws.
 *
 * Licence: the free api.open-meteo.com tier is for non-commercial use. With OPEN_METEO_API_KEY set the
 * client uses the commercial customer-api host instead (docs/API.md).
 */
export const OPEN_METEO_CUSTOMER_URL = "https://customer-api.open-meteo.com/v1/forecast";
export const RISK_WEATHER_MODEL = "jma_seamless";

export function riskForecastUrl(locations: WeatherLocation[] = RISK_POINTS, apiKey: string | null = null): string {
  const p = new URLSearchParams({
    latitude: locations.map((l) => l.latitude).join(","),
    longitude: locations.map((l) => l.longitude).join(","),
    hourly: FORECAST_VARS.join(","),
    models: RISK_WEATHER_MODEL,
    wind_speed_unit: "kmh",
    timezone: "GMT",
    past_days: "1",
    forecast_days: "4",
  });
  if (apiKey) p.set("apikey", apiKey);
  return `${apiKey ? OPEN_METEO_CUSTOMER_URL : OPEN_METEO_URL}?${p.toString()}`;
}

export class RiskWeatherClient implements WeatherClient {
  private cache: { at: number; samples: WeatherSample[] } | null = null;
  private inflight: Promise<WeatherSample[]> | null = null;
  constructor(
    private readonly fetchImpl: FetchLike = fetch,
    private readonly opts: { apiKey?: string | null; ttlMs?: number; timeoutMs?: number; now?: () => number; logger?: Pick<Console, "warn"> } = {},
  ) {}

  async samples(): Promise<WeatherSample[]> {
    const now = (this.opts.now ?? Date.now)();
    if (this.cache && now - this.cache.at < (this.opts.ttlMs ?? 30 * 60_000)) return this.cache.samples;
    this.inflight ??= this.load(now).finally(() => {
      this.inflight = null;
    });
    return this.inflight;
  }

  private async load(now: number): Promise<WeatherSample[]> {
    const ctrl = new AbortController();
    const timer = setTimeout(() => ctrl.abort(), this.opts.timeoutMs ?? 6_000);
    try {
      const res = await this.fetchImpl(riskForecastUrl(RISK_POINTS, this.opts.apiKey ?? null), {
        headers: { "User-Agent": USER_AGENT, Accept: "application/json" },
        signal: ctrl.signal,
      });
      if (!res.ok) throw new Error(`HTTP ${res.status}`);
      const samples = parseForecast(await res.json(), RISK_POINTS);
      this.cache = { at: now, samples };
      return samples;
    } catch (err) {
      (this.opts.logger ?? console).warn(`[risk] weather forecast unavailable: ${(err as Error)?.message ?? err}`);
      return this.cache?.samples ?? [];
    } finally {
      clearTimeout(timer);
    }
  }
}

/** Forecast maxima for one line over a window. Null = no forecast for that variable. */
export interface WindowWeather {
  gustMaxMs: number | null;
  rainMaxMmH: number | null;
  snowMaxCmH: number | null;
  /** End of the hour with the strongest gust (ISO), null without gust data. */
  gustPeakAt: string | null;
}

/** Hourly samples whose hour ends in (from, to], at the given points. */
export function windowWeather(samples: WeatherSample[], keys: string[], from: number, to: number): WindowWeather {
  let gust: number | null = null;
  let gustAt: number | null = null;
  let rain: number | null = null;
  let snow: number | null = null;
  const set = new Set(keys);
  for (const s of samples) {
    if (!set.has(s.location) || s.time <= from || s.time > to) continue;
    const g = s.gustKmh === null ? null : s.gustKmh / 3.6;
    if (g !== null && (gust === null || g > gust)) {
      gust = g;
      gustAt = s.time;
    }
    if (s.precipMmH !== null) rain = Math.max(rain ?? 0, s.precipMmH / s.durationH);
    if (s.snowCmH !== null) snow = Math.max(snow ?? 0, s.snowCmH / s.durationH);
  }
  const r1 = (v: number | null) => (v === null ? null : Math.round(v * 10) / 10);
  return { gustMaxMs: r1(gust), rainMaxMmH: r1(rain), snowMaxCmH: r1(snow), gustPeakAt: gustAt === null ? null : new Date(gustAt).toISOString() };
}
