import { z } from "zod";
import { type FetchLike, USER_AGENT } from "../providers/types.js";
import { OPEN_METEO_URL, WEATHER_LOCATIONS, type WeatherLocation } from "../weather/openMeteo.js";
import type { WeatherSample } from "./weatherSummary.js";

/** Serving-time weather: hourly forecast at the same points the recorder logs. Never throws. */
export interface WeatherClient {
  samples(): Promise<WeatherSample[]>;
}

export const FORECAST_VARS = ["temperature_2m", "precipitation", "snowfall", "wind_gusts_10m"] as const;

export function forecastUrl(locations: WeatherLocation[] = WEATHER_LOCATIONS): string {
  const p = new URLSearchParams({
    latitude: locations.map((l) => l.latitude).join(","),
    longitude: locations.map((l) => l.longitude).join(","),
    hourly: FORECAST_VARS.join(","),
    wind_speed_unit: "kmh",
    timezone: "GMT",
    past_days: "1",
    forecast_days: "3",
  });
  return `${OPEN_METEO_URL}?${p.toString()}`;
}

const series = z.array(z.number().nullable()).optional();
const entry = z.object({
  hourly: z.object({ time: z.array(z.string()), temperature_2m: series, precipitation: series, snowfall: series, wind_gusts_10m: series }).passthrough(),
}).passthrough();
const body = z.union([z.array(entry), entry]);

/** Hourly values are sums/means over the preceding hour: one sample per hour, durationH 1. */
export function parseForecast(json: unknown, locations: WeatherLocation[] = WEATHER_LOCATIONS): WeatherSample[] {
  const parsed = body.parse(json);
  const entries = Array.isArray(parsed) ? parsed : [parsed];
  const out: WeatherSample[] = [];
  entries.forEach((e, i) => {
    const loc = locations[i];
    if (!loc) return;
    const h = e.hourly;
    h.time.forEach((t, j) => {
      const time = Date.parse(/[zZ]$/.test(t) ? t : `${t}Z`);
      if (!Number.isFinite(time)) return;
      out.push({
        location: loc.key,
        time,
        durationH: 1,
        precipMmH: h.precipitation?.[j] ?? null,
        snowCmH: h.snowfall?.[j] ?? null,
        gustKmh: h.wind_gusts_10m?.[j] ?? null,
        tempC: h.temperature_2m?.[j] ?? null,
      });
    });
  });
  return out;
}

/** Open-Meteo hourly forecast for all route points in one request, cached 30 min. */
export class OpenMeteoForecastClient implements WeatherClient {
  private cache: { at: number; samples: WeatherSample[] } | null = null;
  private inflight: Promise<WeatherSample[]> | null = null;
  constructor(
    private readonly fetchImpl: FetchLike = fetch,
    private readonly opts: { ttlMs?: number; timeoutMs?: number; now?: () => number; logger?: Pick<Console, "warn"> } = {},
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
    const timer = setTimeout(() => ctrl.abort(), this.opts.timeoutMs ?? 5_000);
    try {
      const res = await this.fetchImpl(forecastUrl(), { headers: { "User-Agent": USER_AGENT, Accept: "application/json" }, signal: ctrl.signal });
      if (!res.ok) throw new Error(`HTTP ${res.status}`);
      const samples = parseForecast(await res.json());
      this.cache = { at: now, samples };
      return samples;
    } catch (err) {
      (this.opts.logger ?? console).warn(`[ml] weather forecast unavailable: ${(err as Error)?.message ?? err}`);
      // Serve stale data rather than none.
      return this.cache?.samples ?? [];
    } finally {
      clearTimeout(timer);
    }
  }
}

/** Fixed samples (tests, evals). */
export class StaticWeatherClient implements WeatherClient {
  constructor(private readonly list: WeatherSample[] = []) {}
  async samples() {
    return this.list;
  }
}
