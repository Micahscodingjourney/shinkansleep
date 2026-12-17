import { z } from "zod";
import type { WeatherObservation } from "../history/types.js";
import { type FetchLike, USER_AGENT } from "../providers/types.js";
import type { ShinkansenLineId as LineId } from "../types.js";

/**
 * Current weather along the Shinkansen network from Open-Meteo (https://open-meteo.com, free,
 * no key, CC BY 4.0). One multi-location request per call. Never throws: on any failure every
 * location comes back as a `missing: true` row, so gaps are explicit in the training data.
 */
export const OPEN_METEO_URL = "https://api.open-meteo.com/v1/forecast";

export interface WeatherLocation {
  key: string;
  latitude: number;
  longitude: number;
  /** Lines this point is relevant for. */
  lines: LineId[];
}

/** Points chosen where weather typically disrupts service (snow, wind, heavy rain). */
export const WEATHER_LOCATIONS: WeatherLocation[] = [
  { key: "tokyo", latitude: 35.681, longitude: 139.767, lines: ["tokaido", "tohoku", "joetsu", "hokuriku", "yamagata", "akita", "hokkaido"] },
  { key: "shizuoka", latitude: 34.972, longitude: 138.389, lines: ["tokaido"] },
  { key: "nagoya", latitude: 35.171, longitude: 136.882, lines: ["tokaido"] },
  { key: "maibara", latitude: 35.315, longitude: 136.291, lines: ["tokaido"] },
  { key: "osaka", latitude: 34.733, longitude: 135.5, lines: ["tokaido", "sanyo"] },
  { key: "hiroshima", latitude: 34.398, longitude: 132.475, lines: ["sanyo"] },
  { key: "hakata", latitude: 33.59, longitude: 130.42, lines: ["sanyo", "kyushu"] },
  { key: "kumamoto", latitude: 32.79, longitude: 130.689, lines: ["kyushu"] },
  { key: "kagoshima", latitude: 31.584, longitude: 130.541, lines: ["kyushu"] },
  { key: "nagasaki", latitude: 32.752, longitude: 129.87, lines: ["nishiKyushu"] },
  { key: "sendai", latitude: 38.26, longitude: 140.882, lines: ["tohoku", "yamagata", "akita", "hokkaido"] },
  { key: "morioka", latitude: 39.701, longitude: 141.136, lines: ["tohoku", "akita", "hokkaido"] },
  { key: "yamagata", latitude: 38.248, longitude: 140.328, lines: ["yamagata"] },
  { key: "akita", latitude: 39.717, longitude: 140.129, lines: ["akita"] },
  { key: "niigata", latitude: 37.912, longitude: 139.061, lines: ["joetsu"] },
  { key: "nagano", latitude: 36.643, longitude: 138.189, lines: ["hokuriku"] },
  { key: "kanazawa", latitude: 36.578, longitude: 136.648, lines: ["hokuriku"] },
  { key: "hakodate", latitude: 41.905, longitude: 140.648, lines: ["hokkaido"] },
  { key: "sapporo", latitude: 43.069, longitude: 141.351, lines: ["hokkaido"] },
];

export const CURRENT_VARS = ["temperature_2m", "precipitation", "snowfall", "wind_speed_10m", "wind_gusts_10m", "weather_code"] as const;

export function openMeteoUrl(locations: WeatherLocation[] = WEATHER_LOCATIONS): string {
  const p = new URLSearchParams({
    latitude: locations.map((l) => l.latitude).join(","),
    longitude: locations.map((l) => l.longitude).join(","),
    current: CURRENT_VARS.join(","),
    wind_speed_unit: "kmh",
    timezone: "GMT",
  });
  return `${OPEN_METEO_URL}?${p.toString()}`;
}

const numOrNull = z.number().nullable().optional();
const locationSchema = z.object({
  latitude: z.number(),
  longitude: z.number(),
  current: z
    .object({
      time: z.string(),
      temperature_2m: numOrNull,
      precipitation: numOrNull,
      snowfall: numOrNull,
      wind_speed_10m: numOrNull,
      wind_gusts_10m: numOrNull,
      weather_code: numOrNull,
    })
    .passthrough(),
}).passthrough();

/** Open-Meteo returns an object for one location and an array for several. */
const responseSchema = z.union([z.array(locationSchema), locationSchema]);

const nn = (v: number | null | undefined): number | null => (typeof v === "number" && Number.isFinite(v) ? v : null);

/** Open-Meteo "time" in GMT has no zone suffix ("2026-12-15T06:00"); make it ISO UTC. */
function toIsoUtc(t: string): string | null {
  const d = new Date(/[zZ]|[+-]\d\d:?\d\d$/.test(t) ? t : `${t}Z`);
  return Number.isNaN(d.getTime()) ? null : d.toISOString();
}

export function missingWeather(locations: WeatherLocation[], observedAt: Date): WeatherObservation[] {
  return locations.map((l) => ({
    observedAt: observedAt.toISOString(),
    location: l.key,
    latitude: l.latitude,
    longitude: l.longitude,
    lines: [...l.lines],
    weatherTime: null,
    temperatureC: null,
    precipitationMm: null,
    snowfallCm: null,
    windSpeedKmh: null,
    windGustsKmh: null,
    weatherCode: null,
    missing: true,
    reason: "change",
  }));
}

/**
 * Map an Open-Meteo response onto `locations` (same order as requested). A location absent from
 * the response, or with an unparseable entry, becomes a missing row. Throws only if the whole
 * body has an unexpected shape.
 */
export function parseOpenMeteo(body: unknown, locations: WeatherLocation[], observedAt: Date): WeatherObservation[] {
  const parsed = responseSchema.parse(body);
  const entries = Array.isArray(parsed) ? parsed : [parsed];
  const missing = missingWeather(locations, observedAt);
  return locations.map((l, i) => {
    const e = entries[i];
    if (!e) return missing[i]!;
    const c = e.current;
    return {
      ...missing[i]!,
      weatherTime: toIsoUtc(c.time),
      temperatureC: nn(c.temperature_2m),
      precipitationMm: nn(c.precipitation),
      snowfallCm: nn(c.snowfall),
      windSpeedKmh: nn(c.wind_speed_10m),
      windGustsKmh: nn(c.wind_gusts_10m),
      weatherCode: nn(c.weather_code),
      missing: false,
    };
  });
}

export interface WeatherSource {
  /** Never throws. */
  fetchWeather(signal?: AbortSignal): Promise<WeatherObservation[]>;
}

export class OpenMeteoClient implements WeatherSource {
  constructor(
    private readonly fetchImpl: FetchLike = fetch,
    private readonly opts: { locations?: WeatherLocation[]; timeoutMs?: number; now?: () => Date; logger?: Pick<Console, "warn"> } = {},
  ) {}

  async fetchWeather(signal?: AbortSignal): Promise<WeatherObservation[]> {
    const locations = this.opts.locations ?? WEATHER_LOCATIONS;
    const now = (this.opts.now ?? (() => new Date()))();
    const timeoutMs = this.opts.timeoutMs ?? 10_000;
    const ctrl = new AbortController();
    const onAbort = () => ctrl.abort();
    signal?.addEventListener("abort", onAbort, { once: true });
    let timer: NodeJS.Timeout | undefined;
    const timeout = new Promise<never>((_, reject) => {
      timer = setTimeout(() => {
        ctrl.abort();
        reject(new Error(`timed out after ${timeoutMs} ms`));
      }, timeoutMs);
    });
    try {
      const load = async () => {
        const res = await this.fetchImpl(openMeteoUrl(locations), {
          headers: { "User-Agent": USER_AGENT, Accept: "application/json" },
          signal: ctrl.signal,
        });
        if (!res.ok) throw new Error(`HTTP ${res.status}`);
        return (await res.json()) as unknown;
      };
      // Race too: a fetch that ignores the signal must not hang the recorder.
      const body = await Promise.race([load(), timeout]);
      return parseOpenMeteo(body, locations, now);
    } catch (err) {
      (this.opts.logger ?? console).warn(`[weather] Open-Meteo failed: ${(err as Error)?.message ?? err}`);
      return missingWeather(locations, now);
    } finally {
      clearTimeout(timer);
      signal?.removeEventListener("abort", onAbort);
    }
  }
}
