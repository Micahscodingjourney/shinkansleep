import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import { StatusAggregator } from "../src/aggregator.js";
import { createApp } from "../src/app.js";
import { MemoryKeyValueStore } from "../src/history/kv.js";
import { TokenBucketLimiter } from "../src/reports/rateLimit.js";
import { ReportService } from "../src/reports/service.js";
import { MemoryReportStore } from "../src/reports/store.js";
import {
  buildLineSeatData,
  carMultipliers,
  dayType,
  gravityFlows,
  HALF_LIFE_DAYS,
  KV_KEY,
  lastSegment,
  OdptSeatSource,
  parsePassengerSurveys,
  parseRailways,
  parseStationFacilities,
  posterior,
  SEAT_SHARE,
  seatChance,
  SeatService,
  SeatStats,
  shinkansenPrior,
  stationKey,
  stationWeights,
  subwayPrior,
  type LineSeatData,
} from "../src/seats/index.js";
import { InMemoryDeviceStore } from "../src/store/devices.js";
import type { LineId } from "../src/types.js";
import { FakeProvider } from "./helpers.js";

const fixture = (name: string): unknown => JSON.parse(readFileSync(new URL(`./fixtures/odpt-seats/${name}`, import.meta.url), "utf8"));
const RAILWAYS = [...(fixture("railway-tokyometro.json") as unknown[]), ...(fixture("railway-toei.json") as unknown[])];
const SURVEYS = [...(fixture("passengersurvey-tokyometro.json") as unknown[]), ...(fixture("passengersurvey-toei.json") as unknown[])];
const FACILITIES = [...(fixture("stationfacility-tokyometro.json") as unknown[]), ...(fixture("stationfacility-toei.json") as unknown[])];
const BUILT = buildLineSeatData(RAILWAYS, SURVEYS, FACILITIES);
const TOZAI = BUILT.lines.get("metroTozai")!;
const idx = (key: string) => TOZAI.stations.findIndex((s) => s.key === key);

/** Seat source backed by the fixtures. */
const fixtureSource = {
  line: async (line: LineId) => {
    const data = BUILT.lines.get(line);
    return data ? { data, aliases: BUILT.aliases.get(line) ?? {} } : null;
  },
};

// Wednesday 2026-12-16, JST.
const jstAt = (h: number, m = 10, day = 16) => new Date(Date.UTC(2026, 11, day, h - 9, m));
const NOW = jstAt(9, 0);
const DEV = (i: number) => `6f1d2c3b-0a4e-4f5a-9b8c-${String(i).padStart(12, "0")}`;
const mean = (xs: number[]) => xs.reduce((a, b) => a + b, 0) / xs.length;

function service(opts: { stats?: SeatStats; now?: () => Date } = {}) {
  return new SeatService({
    source: fixtureSource,
    stats: opts.stats ?? new SeatStats(null),
    now: opts.now ?? (() => NOW),
    deviceLimiter: new TokenBucketLimiter(1000, 1000),
    ipLimiter: new TokenBucketLimiter(1000, 1000),
  });
}

describe("ODPT parsing", () => {
  it("normalizes station names from the app, ODPT ids and titles to one key", () => {
    expect(stationKey("monzen-nakacho")).toBe("monzennakacho");
    expect(stationKey(lastSegment("odpt.Station:TokyoMetro.Tozai.MonzenNakacho"))).toBe("monzennakacho");
    expect(stationKey("Shin-Ōsaka · 新大阪")).toBe("shinosaka");
    expect(stationKey("大手町")).toBe("大手町");
  });

  it("reads railways in station order, skipping branches and junk", () => {
    const r = parseRailways(RAILWAYS);
    expect(r.map((x) => x.line).sort()).toEqual(["metroTozai", "toeiShinjuku"]);
    const tozai = r.find((x) => x.line === "metroTozai")!;
    expect(tozai.stations).toHaveLength(23);
    expect(tozai.stations[0]!.key).toBe("nakano");
    expect(tozai.stations[22]!.key).toBe("nishifunabashi");
    expect(tozai.ascending).toBe("odpt.RailDirection:TokyoMetro.NishiFunabashi");
    expect(tozai.aliases["大手町"]).toBe("otemachi");
    expect(parseRailways("nope")).toEqual([]);
  });

  it("takes the latest survey year and doubles boardings-only surveys", () => {
    const j = parsePassengerSurveys(SURVEYS);
    expect(j.otemachi).toBe(330000);
    expect(j.jimbocho).toBe(80000); // 40 000 boardings × 2
    expect(j.bogus).toBeUndefined();
    expect(parsePassengerSurveys({})).toEqual({});
  });

  it("reads platform spots with exits and transfers, skipping malformed rows", () => {
    const spots = parseStationFacilities(FACILITIES);
    expect(spots.filter((s) => s.station === "takebashi")).toEqual([]);
    const car3 = spots.find((s) => s.station === "otemachi" && s.car === 3 && s.direction === "odpt.RailDirection:TokyoMetro.Nakano")!;
    expect(car3.transfers).toEqual(["Hanzomon"]);
    expect(car3.exits).toEqual(["丸の内北口"]);
    expect(TOZAI.cars).toBe(10);
    expect(TOZAI.journeys.kiba).toBe(70000);
  });
});

describe("prior", () => {
  it("gravity flows conserve riders and fill the middle of the line", () => {
    const w = [100, 50, 300, 50, 100];
    const f = gravityFlows(w);
    const sum = (xs: number[]) => xs.reduce((a, b) => a + b, 0);
    expect(sum(f.board.asc) + sum(f.board.desc)).toBeCloseTo(sum(w) / 2, 6);
    expect(sum(f.board.asc)).toBeCloseTo(sum(f.alight.asc), 6);
    expect(f.depart.asc[4]).toBe(0);
    expect(f.depart.asc[1]).toBeGreaterThan(f.depart.asc[0]!);
    expect(f.centre).toBe(2);
  });

  it("seat chance: empty trains seat everyone, packed trains few, monotone in load", () => {
    expect(seatChance(0, 0, 0.1, 0)).toBeCloseTo(0.95, 6);
    expect(seatChance(1.4, 0.05, 0.1, 0.05)).toBeLessThan(0.15);
    let prev = 1;
    for (let load = 0; load <= 1.6; load += 0.1) {
      const p = seatChance(load, 0.1, 0.1, 0.2);
      expect(p).toBeLessThanOrEqual(prev + 1e-9);
      prev = p;
    }
    expect(SEAT_SHARE).toBeGreaterThan(0.3);
  });

  it("rush hour towards the centre is worse than midday and weekends", () => {
    const at = (hour: number, day: "weekday" | "holiday") => subwayPrior({ data: TOZAI, fromIndex: idx("kasai"), toIndex: idx("otemachi"), hour, day });
    const rush = mean(at(8, "weekday").map((c) => c.mu));
    expect(rush).toBeLessThan(0.25);
    expect(mean(at(14, "weekday").map((c) => c.mu))).toBeGreaterThan(rush + 0.3);
    expect(mean(at(8, "holiday").map((c) => c.mu))).toBeGreaterThan(rush + 0.3);
    // Outbound in the morning is easier than inbound.
    const outbound = mean(subwayPrior({ data: TOZAI, fromIndex: idx("otemachi"), toIndex: idx("kasai"), hour: 8, day: "weekday" }).map((c) => c.mu));
    expect(outbound).toBeGreaterThan(rush);
  });

  it("cars by busy stairs and transfers are more crowded; multipliers average 1", () => {
    const w = stationWeights(TOZAI);
    const m = carMultipliers(TOZAI, w, TOZAI.descending);
    expect(m).toHaveLength(10);
    expect(mean(m)).toBeCloseTo(1, 6);
    expect(m[2]).toBeGreaterThan(m[0]!); // car 3: Hanzomon transfer at Otemachi
    // No facility data: end cars slightly emptier.
    const bare: LineSeatData = { ...TOZAI, spots: [] };
    const e = carMultipliers(bare, w, null);
    expect(e[0]).toBeLessThan(e[4]!);
    expect(mean(e)).toBeCloseTo(1, 6);
  });

  it("Shinkansen: non-reserved cars 1-3, better at the start, Nozomi all-reserved in peak season", () => {
    const normal = shinkansenPrior({ line: "tokaido", fromIndex: 0, toIndex: 15, at: jstAt(11, 0, 16), day: "weekday" })!;
    expect(normal.cars.map((c) => c.car)).toEqual([1, 2, 3]);
    expect(normal.origin).toBe(true);
    const shinagawa = shinkansenPrior({ line: "tokaido", fromIndex: 1, toIndex: 15, at: jstAt(11, 0, 16), day: "weekday" })!;
    expect(shinagawa.cars[0]!.mu).toBeLessThan(normal.cars[0]!.mu);
    const newYear = shinkansenPrior({ line: "tokaido", fromIndex: 1, toIndex: 15, at: jstAt(11, 0, 29), day: "weekday" })!;
    expect(newYear.allReservedNozomi).toBe(true);
    expect(newYear.cars[0]!.mu).toBeLessThan(shinagawa.cars[0]!.mu * 0.5);
    expect(shinkansenPrior({ line: "tohoku", fromIndex: 0, toIndex: 3, at: NOW, day: "weekday" })).toBeNull();
  });

  it("day type: weekends and Japanese holidays", () => {
    expect(dayType(jstAt(8, 0, 16))).toBe("weekday");
    expect(dayType(jstAt(8, 0, 19))).toBe("holiday"); // Saturday
    expect(dayType(new Date(Date.UTC(2027, 0, 11, 0)))).toBe("holiday"); // Coming of Age Day 2027
  });
});

describe("hierarchical Beta-Binomial", () => {
  const priors = [1, 2, 3, 4].map((car) => ({ car, mu: 0.3 }));

  it("returns the prior without reports", () => {
    for (const p of posterior(priors, new Map())) expect(p.pSeat).toBeCloseTo(0.3, 6);
  });

  it("a car's own reports move it most; neighbours learn through the line level", () => {
    const post = posterior(priors, new Map([[3, { s: 6, f: 0 }]]));
    const car3 = post.find((p) => p.car === 3)!;
    const car1 = post.find((p) => p.car === 1)!;
    expect(car3.pSeat).toBeGreaterThan(0.6);
    expect(car1.pSeat).toBeGreaterThan(0.3);
    expect(car1.pSeat).toBeLessThan(car3.pSeat);
    // Car 3's own reports are not counted twice: its pooled prior ignores them.
    expect(car3.pooledMu).toBeCloseTo(0.3, 6);
  });

  it("standing reports pull odds down; line-only reports shift every car alike", () => {
    const down = posterior(priors, new Map(), { s: 0, f: 10 });
    for (const p of down) expect(p.pSeat).toBeLessThan(0.2);
    expect(new Set(down.map((p) => p.pSeat.toFixed(6))).size).toBe(1);
  });
});

describe("SeatStats", () => {
  const q = { line: "metroTozai" as const, dir: "desc" as const, station: "kasai", hour: 8, day: "weekday" as const };
  const cell = { line: "metroTozai" as const, dir: "desc" as const, station: "kasai", car: 5, hour: 8, day: "weekday" as const };
  const cars = new Set([1, 2, 3, 4, 5, 6, 7, 8, 9, 10]);

  it("decays with a half-life and weights neighbouring hours and stations", async () => {
    const stats = new SeatStats(null);
    await stats.add(cell, true, NOW);
    const later = new Date(NOW.getTime() + HALF_LIFE_DAYS * 86_400_000);
    expect((await stats.collect(q, later, cars)).cars.get(5)!.s).toBeCloseTo(0.5, 6);
    expect((await stats.collect({ ...q, hour: 9 }, NOW, cars)).cars.get(5)!.s).toBeCloseTo(0.5, 6);
    expect((await stats.collect({ ...q, hour: 11 }, NOW, cars)).effective).toBe(0);
    const other = await stats.collect({ ...q, station: "urayasu" }, NOW, cars);
    expect(other.cars.size).toBe(0);
    expect(other.unassigned.s).toBeCloseTo(0.25, 6);
    expect((await stats.collect({ ...q, dir: "asc" }, NOW, cars)).effective).toBe(0);
  });

  it("persists to the key-value store and reloads", async () => {
    const kv = new MemoryKeyValueStore();
    const a = new SeatStats(kv);
    await a.add(cell, false, NOW);
    await a.add(cell, false, NOW);
    await a.flush();
    expect(await kv.get(KV_KEY)).toBeTruthy();
    const b = new SeatStats(kv);
    expect((await b.collect(q, NOW, cars)).cars.get(5)).toEqual({ s: 0, f: 2 });
  });
});

describe("SeatService", () => {
  it("answers the /v1/seats contract for a Tozai ride", async () => {
    const res = await service().seats({ line: "metroTozai", from: "kasai", to: "Otemachi", at: jstAt(8).toISOString() });
    expect(res.ok).toBe(true);
    if (!res.ok) return;
    const b = res.body;
    expect(b.cars).toHaveLength(10);
    for (const c of b.cars) {
      expect(c.pSeat).toBeGreaterThan(0);
      expect(c.pSeat).toBeLessThan(1);
      expect(typeof c.nearExit).toBe("boolean");
    }
    expect(b.best.pSeat).toBe(Math.max(...b.cars.map((c) => c.pSeat)));
    expect(b.best.reason.length).toBeGreaterThan(5);
    expect(b.exitCar).toEqual({ car: 3, exitName: "丸の内北口" });
    expect(b.cars.find((c) => c.car === 3)!.note).toBe("Change for Hanzomon at Otemachi");
    expect(b.cars.find((c) => c.car === 8)!.nearExit).toBe(true);
    expect(b.source).toBe("odpt");
    expect(b.modelVersion).toBe("seats-bb-v1");
  });

  it("accepts kanji station names and handles Shinkansen non-reserved cars", async () => {
    const kanji = await service().seats({ line: "metroTozai", from: "西船橋", to: "大手町" });
    expect(kanji.ok).toBe(true);
    const nozomi = await service().seats({ line: "tokaido", from: "tokyo", to: "kyoto", at: jstAt(11).toISOString() });
    expect(nozomi.ok && nozomi.body.cars.map((c) => c.car)).toEqual([1, 2, 3]);
    expect(nozomi.ok && nozomi.body.exitCar).toBeNull();
    expect(nozomi.ok && nozomi.body.source).toBe("prior");
  });

  it("fails soft with clear errors", async () => {
    const s = service();
    expect(await s.seats({ line: "tohoku", from: "tokyo", to: "sendai" })).toMatchObject({ ok: false, error: "unsupported_line" });
    expect(await s.seats({ line: "yamanote", from: "tokyo", to: "shinagawa" })).toMatchObject({ ok: false, error: "unsupported_line" });
    expect(await s.seats({ line: "metroGinza", from: "shibuya", to: "ueno" })).toMatchObject({ ok: false, error: "no_seat_data" });
    expect(await s.seats({ line: "metroTozai", from: "kasai", to: "mars" })).toMatchObject({ ok: false, error: "unknown_station" });
    expect(await s.seats({ line: "metroTozai", from: "kasai", to: "kasai" })).toMatchObject({ ok: false, error: "same_station" });
    const broken = new SeatService({ source: { line: async () => { throw new Error("down"); } }, stats: new SeatStats(null) });
    expect(await broken.seats({ line: "metroTozai", from: "kasai", to: "otemachi" })).toMatchObject({ ok: false, error: "no_seat_data" });
  });

  it("seat reports raise the car's odds; duplicates within 30 min are refused", async () => {
    let now = NOW;
    const s = service({ now: () => now });
    const q = { line: "metroTozai" as const, from: "kasai", to: "otemachi", at: jstAt(8).toISOString() };
    const before = await s.seats(q);
    for (let i = 0; i < 5; i++) {
      const r = await s.report({ line: "metroTozai", kind: "seat", station: "kasai", to: "otemachi", car: 4, at: jstAt(8).toISOString(), deviceId: DEV(i) }, "1.2.3.4");
      expect(r.ok).toBe(true);
    }
    const dup = await s.report({ line: "metroTozai", kind: "standing", station: "kasai", to: "otemachi", car: 4, deviceId: DEV(0) }, "1.2.3.4");
    expect(dup).toMatchObject({ ok: false, error: "duplicate" });
    now = new Date(NOW.getTime() + 31 * 60_000);
    const after = await s.seats(q);
    if (!before.ok || !after.ok) throw new Error("expected answers");
    const p = (b: typeof after.body, car: number) => b.cars.find((c) => c.car === car)!.pSeat;
    expect(p(after.body, 4)).toBeGreaterThan(p(before.body, 4) + 0.3);
    expect(p(after.body, 9)).toBeGreaterThan(p(before.body, 9)); // pooled through the line level
    expect(after.body.best.car).toBe(4);
    expect(after.body.best.reason).toContain("Riders");
    expect(after.body.source).toBe("odpt+crowd");
    expect(after.body.reports).toBeGreaterThanOrEqual(5);
  });

  it("rate limits seat reports per device (burst 4, then one per 10 min)", async () => {
    const s = new SeatService({ source: fixtureSource, stats: new SeatStats(null), now: () => NOW });
    const lines = ["tokaido", "sanyo", "kyushu", "metroTozai", "toeiShinjuku"] as const;
    const results = [];
    for (const [i, line] of lines.entries()) results.push(await s.report({ line, kind: "standing", station: "x", deviceId: DEV(1) }, `10.0.0.${i}`));
    expect(results.slice(0, 4).every((r) => r.ok)).toBe(true);
    expect(results[4]).toMatchObject({ ok: false, error: "rate_limited" });
  });
});

describe("routes", () => {
  const makeApp = (withSeats = true) => {
    const aggregator = new StatusAggregator([new FakeProvider("fake", [], () => [])]);
    return createApp({
      aggregator,
      store: new InMemoryDeviceStore(),
      reports: new ReportService(new MemoryReportStore(), { now: () => NOW }),
      seats: withSeats ? service() : null,
      now: () => NOW,
      limits: { apiLimiter: new TokenBucketLimiter(1000, 1000) },
    });
  };
  const post = (body: unknown) => ({ method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify(body) });

  it("GET /v1/seats: 200, 400, 404", async () => {
    const app = makeApp();
    const ok = await app.request(`/v1/seats?line=metroTozai&from=kasai&to=otemachi&at=${encodeURIComponent(jstAt(8).toISOString())}`);
    expect(ok.status).toBe(200);
    expect(ok.headers.get("cache-control")).toContain("max-age=300");
    const body = (await ok.json()) as { cars: unknown[]; best: { car: number }; exitCar: unknown; source: string };
    expect(Object.keys(body)).toEqual(expect.arrayContaining(["cars", "best", "exitCar", "source"]));
    expect((await app.request("/v1/seats?line=metroTozai&from=kasai")).status).toBe(400);
    expect((await app.request("/v1/seats?line=nope&from=a&to=b")).status).toBe(400);
    const nf = await app.request("/v1/seats?line=tohoku&from=tokyo&to=sendai");
    expect(nf.status).toBe(404);
    expect(await nf.json()).toEqual({ error: "unsupported_line" });
    expect((await makeApp(false).request("/v1/seats?line=metroTozai&from=kasai&to=otemachi")).status).toBe(404);
  });

  it("POST /v1/reports routes seat/standing to the seat model and leaves disruption summaries alone", async () => {
    const app = makeApp();
    const r = await app.request("/v1/reports", post({ line: "metroTozai", kind: "seat", station: "kasai", to: "otemachi", car: 4, deviceId: DEV(7) }));
    expect(r.status).toBe(201);
    expect(await r.json()).toMatchObject({ line: "metroTozai", kind: "seat", station: "kasai" });
    expect((await app.request("/v1/reports", post({ line: "metroTozai", kind: "standing", station: "kasai", deviceId: DEV(7) }))).status).toBe(409);
    expect((await app.request("/v1/reports", post({ line: "metroTozai", kind: "seat", deviceId: DEV(8) }))).status).toBe(400);
    expect((await app.request("/v1/reports", post({ line: "metroTozai", kind: "slow", deviceId: DEV(9) }))).status).toBe(201);
    const summary = (await (await app.request("/v1/reports/summary?line=metroTozai")).json()) as { total: number; counts: Record<string, number> };
    expect(summary.total).toBe(1);
    expect(summary.counts).toEqual({ not_moving: 0, slow: 1, crowded: 0, resumed: 0 });
    // Without the seat model the kind is simply not accepted.
    expect((await makeApp(false).request("/v1/reports", post({ line: "metroTozai", kind: "seat", station: "kasai", deviceId: DEV(1) }))).status).toBe(400);
  });
});

describe("OdptSeatSource", () => {
  const byType = (url: string): unknown => {
    const u = new URL(url);
    const op = u.searchParams.get("odpt:operator")!.endsWith("Toei") ? "toei" : "tokyometro";
    const type = u.pathname.split("odpt:")[1]!.toLowerCase();
    return fixture(`${type}-${op}.json`);
  };

  it("uses the keyed endpoint, falls back to the public centre, and caches", async () => {
    const urls: string[] = [];
    const fetchImpl = async (url: string) => {
      urls.push(url);
      if (url.includes("api.odpt.org") && url.includes("Toei")) return new Response("nope", { status: 403 });
      return new Response(JSON.stringify(byType(url)), { status: 200 });
    };
    const src = new OdptSeatSource({ consumerKey: "k", fetchImpl });
    const tozai = await src.line("metroTozai");
    expect(tozai?.data.stations).toHaveLength(23);
    expect((await src.line("toeiShinjuku"))?.data.journeys.jimbocho).toBe(80000);
    expect(urls.some((u) => u.startsWith("https://api.odpt.org/api/v4/odpt:Railway") && u.includes("acl%3AconsumerKey=k"))).toBe(true);
    expect(urls.some((u) => u.startsWith("https://api-public.odpt.org/api/v4/odpt:Railway") && u.includes("Toei"))).toBe(true);
    const n = urls.length;
    await src.line("metroTozai");
    expect(urls.length).toBe(n);
  });

  it("never throws: failures give no data and back off", async () => {
    let calls = 0;
    let t = 0;
    const src = new OdptSeatSource({ consumerKey: null, now: () => t, fetchImpl: async () => { calls++; throw new Error("offline"); } });
    expect(await src.line("metroTozai")).toBeNull();
    const after = calls;
    expect(after).toBe(6);
    expect(await src.line("metroTozai")).toBeNull();
    expect(calls).toBe(after);
    t = 31 * 60_000;
    await src.line("metroTozai");
    expect(calls).toBe(after * 2);
  });
});
