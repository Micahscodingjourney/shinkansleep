import { describe, expect, it } from "vitest";
import { StatusAggregator } from "../../src/aggregator.js";
import { createApp } from "../../src/app.js";
import { MemoryKeyValueStore } from "../../src/history/kv.js";
import { MemoryHistoryStore } from "../../src/history/store.js";
import type { LineObservation, WeatherObservation } from "../../src/history/types.js";
import type { WeatherSample } from "../../src/ml/weatherSummary.js";
import { StaticWeatherClient } from "../../src/ml/weatherForecast.js";
import { riskPointKeys } from "../../src/risk/areas.js";
import { BIN_MS, buildRiskWindows } from "../../src/risk/dataset.js";
import { registerRiskRoutes } from "../../src/risk/routes.js";
import { WARNING_CODES, StaticWarningSource } from "../../src/risk/jma.js";
import { LEVEL_MEDIUM, PRIOR_W } from "../../src/risk/model.js";
import { StaticQuakeSource, type QuakeReport } from "../../src/risk/quake.js";
import { ACI_KV_KEY, MODEL_KV_KEY, RISK_WINDOW_MS, RiskService } from "../../src/risk/service.js";
import { InMemoryDeviceStore } from "../../src/store/devices.js";
import { quiet } from "../helpers.js";

const NOW = new Date("2026-12-18T12:00:00Z"); // 21:00 JST, the night before
const H = 3_600_000;
const TOKEN = "f00d".repeat(16);

function gusts(line: Parameters<typeof riskPointKeys>[0], ms: number, rain = 0, at = NOW.getTime() + 10 * H): WeatherSample[] {
  return riskPointKeys(line).map((location) => ({ location, time: at, durationH: 1, precipMmH: rain, snowCmH: 0, gustKmh: ms * 3.6, tempC: 4 }));
}

const advisory = { ...WARNING_CODES["15"]!, office: "120000", code: "15" };
const quake: QuakeReport = { at: new Date(NOW.getTime() - 30 * 60_000).toISOString(), epicenter: "千葉県北西部", magnitude: 5.1, maxScale: 45, points: [{ pref: "千葉県", scale: 45 }] };

function service(opts: { samples?: WeatherSample[]; warnings?: Record<string, (typeof advisory)[]>; quakes?: QuakeReport[]; now?: () => Date; history?: MemoryHistoryStore; kv?: MemoryKeyValueStore } = {}) {
  return new RiskService({
    weather: new StaticWeatherClient(opts.samples ?? []),
    warnings: new StaticWarningSource(opts.warnings ?? {}),
    quakes: new StaticQuakeSource(opts.quakes ?? []),
    history: opts.history ?? null,
    kv: opts.kv ?? null,
    now: opts.now ?? (() => NOW),
    logger: quiet,
  });
}

describe("RiskService", () => {
  it("Keiyo, gusts 22 m/s and a strong wind advisory in Chiba: high, with numeric drivers", async () => {
    const r = await service({ samples: gusts("keiyo", 22), warnings: { "120000": [advisory] } }).get("keiyo", NOW);
    expect(Object.keys(r).sort()).toEqual(["at", "drivers", "generatedAt", "level", "line", "modelVersion", "p", "quake", "source", "warnings", "weather"]);
    expect(r).toMatchObject({ line: "keiyo", at: NOW.toISOString(), level: "high", quake: null, source: "prior", modelVersion: "risk-prior-v1", warnings: ["Strong wind advisory (Chiba)"] });
    expect(r.p).toBeGreaterThanOrEqual(0.5);
    expect(r.p).toBe(Math.round(r.p * 100) / 100);
    expect(r.weather.gustMaxMs).toBe(22);
    expect(r.drivers[0]).toEqual({ text: "Gusts up to 22 m/s forecast (trains slow at 20 m/s and stop at 25 m/s)", textJa: "最大瞬間風速22m/sの予報（20m/sで徐行、25m/sで運転見合わせ）" });
    expect(r.drivers[1]!.text).toBe("JMA strong wind advisory in effect (Chiba)");
    expect(r.drivers[1]!.textJa).toBe("気象庁の強風注意報が発表中（千葉県）");
  });

  it("calm night: low, no drivers, no warnings", async () => {
    const r = await service({ samples: gusts("keiyo", 6) }).get("keiyo", NOW);
    expect(r.level).toBe("low");
    expect(r.drivers).toEqual([]);
    expect(r.warnings).toEqual([]);
  });

  it("forecast outside the 12 h window does not count", async () => {
    const r = await service({ samples: gusts("keiyo", 30, 0, NOW.getTime() + 14 * H) }).get("keiyo", NOW);
    expect(r.level).toBe("low");
  });

  it("a shindo 5- quake in Chiba flags Tozai as likely held, with a JST clock in the driver", async () => {
    const r = await service({ samples: gusts("metroTozai", 5), quakes: [quake] }).get("metroTozai", NOW);
    expect(r.quake).toEqual({ maxShindo: "5-", epicenter: "千葉県北西部", at: quake.at });
    expect(r.p).toBeGreaterThanOrEqual(LEVEL_MEDIUM);
    expect(r.drivers[0]!.text).toBe("Shindo 5- earthquake at 20:30 (千葉県北西部): trains are likely held for track inspection");
    expect(r.drivers[0]!.textJa).toBe("20:30に震度5弱の地震（千葉県北西部）：点検のため運転見合わせの可能性");
    // Not on a line that does not cross Chiba.
    expect((await service({ quakes: [quake] }).get("tokyuToyoko", NOW)).quake).toBeNull();
  });

  it("warnings are ignored for windows more than a day ahead", async () => {
    const r = await service({ warnings: { "120000": [advisory] } }).get("keiyo", new Date(NOW.getTime() + 30 * H));
    expect(r.warnings).toEqual([]);
  });

  it("says so when no forecast is available, and still answers", async () => {
    const r = await service({ samples: [] }).get("yamanote", NOW);
    expect(r.weather).toEqual({ gustMaxMs: null, rainMaxMmH: null, snowMaxCmH: null, gustPeakAt: null });
    expect(r.drivers.at(-1)!.text).toMatch(/No weather forecast/);
  });

  it("conformal tracking: missed disruptions raise later risks (never lower them)", async () => {
    const history = new MemoryHistoryStore();
    const kv = new MemoryKeyValueStore();
    let now = NOW.getTime();
    const svc = service({ samples: [], history, kv, now: () => new Date(now) });
    const before = (await svc.get("keiyo", new Date(now))).p;
    // Every hour for 3 days: a forecast for every line; Keiyo is suspended in every window.
    for (let h = 0; h < 72; h++) {
      await history.appendLines([{ observedAt: new Date(now).toISOString(), line: "keiyo", kind: "suspended", delayMinutes: null, source: "test", message: null, fetchedAt: new Date(now).toISOString(), reason: "change" } satisfies LineObservation]);
      await svc.track();
      now += H;
    }
    const st = svc.aciState();
    expect(st.n).toBeGreaterThan(40);
    expect(st.alphaT).toBeLessThan(0.1);
    const after = (await svc.get("keiyo", new Date(now))).p;
    expect(after).toBeGreaterThan(before);
    const stored = await kv.get<{ state: { n: number }; pending: unknown[] }>(ACI_KV_KEY);
    expect(stored!.state.n).toBe(st.n);
    expect(stored!.pending.length).toBeGreaterThan(0);
    // Reloads from the KV store.
    const again = service({ samples: [], history, kv, now: () => new Date(now) });
    expect((await again.get("keiyo", new Date(now))).p).toBe(after);
    expect(RISK_WINDOW_MS).toBe(12 * H);
  });
});

describe("training windows from history", () => {
  it("labels 12 h windows from line rows and takes features from logged weather", async () => {
    const history = new MemoryHistoryStore();
    const from = new Date("2026-12-01T00:00:00Z");
    const to = new Date(from.getTime() + 2 * 86_400_000);
    const lines: LineObservation[] = [];
    const weather: WeatherObservation[] = [];
    for (let t = from.getTime(); t < to.getTime(); t += 30 * 60_000) {
      const stormy = t >= from.getTime() + 24 * H && t < from.getTime() + 30 * H;
      lines.push({ observedAt: new Date(t).toISOString(), line: "keiyo", kind: stormy ? "suspended" : "normal", delayMinutes: null, source: "test", message: null, fetchedAt: new Date(t).toISOString(), reason: "change" });
      weather.push({ observedAt: new Date(t).toISOString(), location: "tokyo", latitude: 35.681, longitude: 139.767, lines: [], weatherTime: null, temperatureC: 5, precipitationMm: stormy ? 2 : 0, snowfallCm: 0, windSpeedKmh: 30, windGustsKmh: stormy ? 90 : 30, weatherCode: 0, missing: false, reason: "change" });
    }
    await history.appendLines(lines);
    await history.appendWeather(weather);
    const rows = await buildRiskWindows(history, from, to, ["keiyo", "yamanote"]);
    // Yamanote has no rows: no windows. Keiyo: 2 days of 3 h bins, a window every 6 h.
    expect(rows).toHaveLength((2 * 8 - 4) / 2 + 1);
    const stormyRows = rows.filter((r) => r.y === 1);
    expect(stormyRows.length).toBeGreaterThan(0);
    for (const r of stormyRows) expect(r.x[1]).toBeGreaterThan(0.9); // 25 m/s gust at the stop speed -> hinge 1
    const calm = rows.find((r) => r.t === from.getTime())!;
    expect(calm).toMatchObject({ y: 0, x: [1, 0, 0, 0, 0, 0, 0] });
    expect(BIN_MS).toBe(3 * H);
  });

  it("refit stores a model (the prior with too little history) and refitIfStale skips a fresh one", async () => {
    const kv = new MemoryKeyValueStore();
    const svc = service({ history: new MemoryHistoryStore(), kv });
    const m = await svc.refit(30);
    expect(m.w).toEqual([...PRIOR_W]);
    expect((await kv.get<{ fittedAt: string }>(MODEL_KV_KEY))!.fittedAt).toBe(NOW.toISOString());
    expect(await svc.refitIfStale(30)).toBe(svc.current());
  });
});

describe("GET /v1/risk/:line", () => {
  function app(risk = service({ samples: gusts("keiyo", 22), warnings: { "120000": [advisory] } })) {
    const a = createApp({ aggregator: new StatusAggregator([], { logger: quiet }), store: new InMemoryDeviceStore(), now: () => NOW });
    registerRiskRoutes(a, { risk, now: () => NOW, adminToken: TOKEN, logger: { error: () => {} } });
    return a;
  }

  it("answers the contract shape with a cache header", async () => {
    const res = await app().request(`/v1/risk/keiyo?at=${encodeURIComponent("2026-12-18T13:00:00Z")}`);
    expect(res.status).toBe(200);
    expect(res.headers.get("cache-control")).toBe("public, max-age=300");
    const body = (await res.json()) as Record<string, unknown>;
    expect(body).toMatchObject({ line: "keiyo", at: "2026-12-18T13:00:00.000Z", level: "high", generatedAt: NOW.toISOString() });
  });

  it("defaults `at` to now", async () => {
    const body = (await (await app().request("/v1/risk/yamanote")).json()) as { at: string };
    expect(body.at).toBe(NOW.toISOString());
  });

  it("404 unsupported_line, 400 invalid_query / invalid_range", async () => {
    const a = app();
    const r404 = await a.request("/v1/risk/narita");
    expect(r404.status).toBe(404);
    expect(((await r404.json()) as { error: string }).error).toBe("unsupported_line");
    expect((await a.request("/v1/risk/keiyo?at=tomorrow")).status).toBe(400);
    const far = await a.request(`/v1/risk/keiyo?at=${encodeURIComponent("2026-12-25T00:00:00Z")}`);
    expect(far.status).toBe(400);
    expect(((await far.json()) as { error: string }).error).toBe("invalid_range");
    expect((await a.request(`/v1/risk/keiyo?at=${encodeURIComponent("2026-12-18T10:00:00Z")}`)).status).toBe(400);
  });

  it("503 instead of a crash when the service fails", async () => {
    const broken = service();
    broken.get = async () => {
      throw new Error("boom");
    };
    const res = await app(broken).request("/v1/risk/keiyo");
    expect(res.status).toBe(503);
  });

  it("admin report needs the token", async () => {
    const a = app();
    expect((await a.request("/v1/admin/risk")).status).toBe(401);
    const ok = await a.request("/v1/admin/risk", { headers: { Authorization: `Bearer ${TOKEN}` } });
    expect(ok.status).toBe(200);
    const body = (await ok.json()) as { model: { w: Record<string, number> }; conformal: { targetCoverage: number } };
    expect(body.model.w.exposedWind).toBe(3.5);
    expect(body.conformal.targetCoverage).toBe(0.9);
  });
});
