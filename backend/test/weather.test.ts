import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import {
  OpenMeteoClient,
  openMeteoUrl,
  parseOpenMeteo,
  WEATHER_LOCATIONS,
  type WeatherLocation,
} from "../src/weather/openMeteo.js";

const fixture = JSON.parse(readFileSync(new URL("./fixtures/openmeteo/current_multi.json", import.meta.url), "utf8")) as unknown;
const LOCS: WeatherLocation[] = [
  { key: "tokyo", latitude: 35.681, longitude: 139.767, lines: ["tokaido"] },
  { key: "nagoya", latitude: 35.171, longitude: 136.882, lines: ["tokaido"] },
  { key: "sapporo", latitude: 43.069, longitude: 141.351, lines: ["hokkaido"] },
];
const NOW = new Date("2026-12-15T06:07:00.000Z");
const quiet = { warn: () => {} };
const jsonResponse = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { "Content-Type": "application/json" } });

describe("Open-Meteo weather", () => {
  it("builds one multi-location request with the current variables", () => {
    const url = new URL(openMeteoUrl(LOCS));
    expect(url.searchParams.get("latitude")).toBe("35.681,35.171,43.069");
    expect(url.searchParams.get("longitude")).toBe("139.767,136.882,141.351");
    expect(url.searchParams.get("current")).toBe("temperature_2m,precipitation,snowfall,wind_speed_10m,wind_gusts_10m,weather_code");
    expect(WEATHER_LOCATIONS.map((l) => l.key)).toEqual(expect.arrayContaining(["tokyo", "nagoya", "osaka", "sendai", "niigata", "kanazawa", "hakata", "sapporo"]));
  });

  it("parses the recorded multi-location fixture in request order", () => {
    const rows = parseOpenMeteo(fixture, LOCS, NOW);
    expect(rows).toHaveLength(3);
    expect(rows[2]).toEqual({
      observedAt: "2026-12-15T06:07:00.000Z",
      location: "sapporo",
      latitude: 43.069,
      longitude: 141.351,
      lines: ["hokkaido"],
      weatherTime: "2026-12-15T06:00:00.000Z",
      temperatureC: -4.3,
      precipitationMm: 0.6,
      snowfallCm: 0.42,
      windSpeedKmh: 22.7,
      windGustsKmh: 46.1,
      weatherCode: 73,
      missing: false,
      reason: "change",
    });
    expect(rows[1]).toMatchObject({ location: "nagoya", temperatureC: 6.1, weatherCode: 61, missing: false });
  });

  it("accepts the single-object form and marks absent locations missing", () => {
    const rows = parseOpenMeteo((fixture as unknown[])[0], LOCS, NOW);
    expect(rows.map((r) => r.missing)).toEqual([false, true, true]);
    expect(rows[1]).toMatchObject({ location: "nagoya", temperatureC: null, weatherTime: null });
  });

  it("null values stay null", () => {
    const one = structuredClone((fixture as Array<{ current: Record<string, unknown> }>)[0]!);
    one.current.snowfall = null;
    delete one.current.wind_gusts_10m;
    const [row] = parseOpenMeteo([one], LOCS.slice(0, 1), NOW);
    expect(row).toMatchObject({ snowfallCm: null, windGustsKmh: null, temperatureC: 8.4 });
  });

  it("client returns parsed rows on success", async () => {
    let calls = 0;
    const client = new OpenMeteoClient(async () => {
      calls++;
      return jsonResponse(fixture);
    }, { locations: LOCS, now: () => NOW, logger: quiet });
    const rows = await client.fetchWeather();
    expect(calls).toBe(1);
    expect(rows.every((r) => !r.missing)).toBe(true);
  });

  it.each([
    ["HTTP error", async () => jsonResponse({ error: true, reason: "rate limited" }, 429)],
    ["network error", async () => { throw new TypeError("fetch failed"); }],
    ["bad shape", async () => jsonResponse({ hello: "world" })],
    ["bad JSON", async () => new Response("<html>")],
  ])("never throws: %s → all locations missing", async (_name, impl) => {
    const client = new OpenMeteoClient(impl, { locations: LOCS, now: () => NOW, logger: quiet });
    const rows = await client.fetchWeather();
    expect(rows.map((r) => [r.location, r.missing])).toEqual([["tokyo", true], ["nagoya", true], ["sapporo", true]]);
  });

  it("times out (even if fetch ignores the abort signal)", async () => {
    const client = new OpenMeteoClient(() => new Promise<Response>(() => {}), { locations: LOCS, now: () => NOW, timeoutMs: 20, logger: quiet });
    const rows = await client.fetchWeather();
    expect(rows.every((r) => r.missing)).toBe(true);
  });
});
