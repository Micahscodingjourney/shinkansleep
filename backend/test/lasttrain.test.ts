import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import { createApp } from "../src/app.js";
import {
  calendarMatches,
  monotoneServiceMinutes,
  parseClock,
  parseTrainTimetables,
  type RailwaySource,
  stationSlug,
  trainsFromStationTimetables,
} from "../src/lasttrain/odpt.js";
import { planLastConnection } from "../src/lasttrain/planner.js";
import { LastTrainService, serviceDay } from "../src/lasttrain/service.js";
import { InMemoryDeviceStore } from "../src/store/devices.js";
import type { LineStatus } from "../src/types.js";

const fixture = (name: string): unknown => JSON.parse(readFileSync(new URL(`./fixtures/odpt-timetable/${name}`, import.meta.url), "utf8"));
const ginza = fixture("metro-ginza-train-timetable.json");
const hibiya = fixture("metro-hibiya-train-timetable.json");
const oedo = fixture("toei-oedo-station-timetable.json");

const RAILWAYS: RailwaySource[] = [
  { railway: "odpt.Railway:TokyoMetro.Ginza", keyed: true },
  { railway: "odpt.Railway:TokyoMetro.Hibiya", keyed: true },
  { railway: "odpt.Railway:Toei.Oedo", keyed: false },
];

/** Serves the fixtures like api.odpt.org / api-public.odpt.org would; records the URLs. */
function fakeOdpt(opts: { failHibiya?: boolean } = {}) {
  const urls: string[] = [];
  const fetchImpl = async (input: string): Promise<Response> => {
    urls.push(input);
    const u = new URL(input);
    const railway = u.searchParams.get("odpt:railway");
    const type = u.pathname.split("/").pop();
    const json = (body: unknown) => new Response(JSON.stringify(body), { status: 200, headers: { "content-type": "application/json" } });
    if (railway === "odpt.Railway:TokyoMetro.Hibiya" && opts.failHibiya) return new Response("boom", { status: 503 });
    if (type === "odpt:TrainTimetable") {
      if (railway === "odpt.Railway:TokyoMetro.Ginza") return json(ginza);
      if (railway === "odpt.Railway:TokyoMetro.Hibiya") return json(hibiya);
      return json([]);
    }
    if (type === "odpt:StationTimetable" && railway === "odpt.Railway:Toei.Oedo") return json(oedo);
    return json([]);
  };
  return { fetchImpl, urls };
}

/** Friday 2026-12-18, hh:mm JST. */
const jst = (h: number, m: number, day = 18) => new Date(Date.UTC(2026, 11, day, h - 9, m));
const status = (line: string, kind: LineStatus["kind"], delayMinutes: number | null, fetchedAt: Date): LineStatus =>
  ({ line, kind, delayMinutes, message: null, source: "test", fetchedAt: fetchedAt.toISOString() }) as LineStatus;

function service(now: Date, statuses: LineStatus[] = [], fetchOpts: { failHibiya?: boolean } = {}, key: string | null = "test-key") {
  const odpt = fakeOdpt(fetchOpts);
  const svc = new LastTrainService({
    fetchImpl: odpt.fetchImpl,
    consumerKey: key,
    statuses: async () => statuses,
    now: () => now,
    railways: RAILWAYS,
    logger: { warn: () => {} },
  });
  return { svc, urls: odpt.urls };
}

describe("ODPT timetable parsing", () => {
  it("maps ODPT station ids to the app's station slugs", () => {
    expect(stationSlug("odpt.Station:TokyoMetro.Ginza.AkasakaMitsuke")).toBe("akasaka-mitsuke");
    expect(stationSlug("odpt.Station:TokyoMetro.Hibiya.KitaSenju")).toBe("kita-senju");
    expect(stationSlug("odpt.Station:Toei.Oedo.KokuritsuKyogijo")).toBe("kokuritsu-kyogijo");
    expect(stationSlug("odpt.Station:JR-East.Yamanote.Shinagawa")).toBe("shinagawa");
    expect(stationSlug("odpt.Railway:TokyoMetro.Ginza")).toBeNull();
    expect(stationSlug(42)).toBeNull();
  });

  it("reads clock times and rolls after-midnight times past 24:00", () => {
    expect(parseClock("23:41")).toBe(23 * 60 + 41);
    expect(parseClock("7:05")).toBe(425);
    expect(parseClock("25:99")).toBeNull();
    expect(parseClock(null)).toBeNull();
    expect(monotoneServiceMinutes([23 * 60 + 50, null, 5, 14])).toEqual([1430, null, 1445, 1454]);
    // A train that starts after midnight belongs to the previous service day.
    expect(monotoneServiceMinutes([10, 20])).toEqual([1450, 1460]);
  });

  it("matches calendars to day types", () => {
    expect(calendarMatches("odpt.Calendar:Weekday", "weekday")).toBe(true);
    expect(calendarMatches("odpt.Calendar:Weekday", "saturday")).toBe(false);
    expect(calendarMatches("odpt.Calendar:SaturdayHoliday", "holiday")).toBe(true);
    expect(calendarMatches("odpt.Calendar:Saturday", "holiday")).toBe(false);
    expect(calendarMatches("odpt.Calendar:Specific.TokyoMetro.NewYearsEve", "weekday")).toBe(false);
  });

  it("parses train timetables, keeping only trains still running in the evening", () => {
    const trains = parseTrainTimetables(ginza);
    // 5 weekday + 3 Saturday/holiday trains, minus the 06:00 one.
    expect(trains).toHaveLength(7);
    const last = trains.find((t) => t.trainNumber === "A2341")!;
    expect(last.line).toBe("metroGinza");
    expect(last.stops.map((s) => s.station)).toEqual(["shibuya", "omotesando", "akasaka-mitsuke", "ginza", "ueno", "asakusa"]);
    expect(last.stops[0]).toEqual({ station: "shibuya", arr: null, dep: 23 * 60 + 41 });
    expect(last.stops[5]).toEqual({ station: "asakusa", arr: 24 * 60 + 15, dep: null });
  });

  it("skips malformed objects instead of throwing", () => {
    expect(parseTrainTimetables({ not: "an array" })).toEqual([]);
    expect(parseTrainTimetables([null, 3, { "odpt:railway": "x" }, { "odpt:railway": "odpt.Railway:Toei.Mita", "odpt:calendar": "odpt.Calendar:Weekday", "odpt:trainTimetableObject": [{ "odpt:departureTime": "nope", "odpt:departureStation": "odpt.Station:Toei.Mita.Mita" }] }])).toEqual([]);
    expect(trainsFromStationTimetables("garbage")).toEqual([]);
  });

  it("rebuilds trains from station timetables when no train timetable is published", () => {
    const trains = trainsFromStationTimetables(oedo);
    expect(trains).toHaveLength(3);
    const last = trains.find((t) => t.trainNumber === "0010E")!;
    expect(last.line).toBe("toeiOedo");
    expect(last.stops.map((s) => [s.station, s.dep])).toEqual([
      ["roppongi", 1450],
      ["aoyama-itchome", 1455],
      ["kokuritsu-kyogijo", 1457],
    ]);
  });
});

describe("planLastConnection", () => {
  const weekday = [...parseTrainTimetables(ginza), ...parseTrainTimetables(hibiya)].filter((t) => t.calendar.endsWith("Weekday"));

  it("finds the latest chain with a change of trains", () => {
    const legs = planLastConnection({ trains: weekday, from: "shibuya", to: "kita-senju", notBefore: 21 * 60 })!;
    expect(legs.map((l) => [l.line, l.from, l.to, l.departs, l.arrives])).toEqual([
      ["metroGinza", "shibuya", "ueno", 23 * 60 + 41, 24 * 60 + 10],
      ["metroHibiya", "ueno", "kita-senju", 24 * 60 + 14, 24 * 60 + 21],
    ]);
  });

  it("a delayed first leg loses the connection and the chain moves to an earlier train", () => {
    const legs = planLastConnection({
      trains: weekday,
      from: "shibuya",
      to: "kita-senju",
      notBefore: 21 * 60,
      delays: new Map([["metroGinza", 5]]),
    })!;
    expect(legs[0]).toMatchObject({ from: "shibuya", departs: 23 * 60 + 28, delayMin: 5 });
    expect(legs[1]).toMatchObject({ from: "ueno", departs: 24 * 60 + 14 });
  });

  it("leaves out suspended lines and says so by finding nothing", () => {
    const legs = planLastConnection({ trains: weekday, from: "shibuya", to: "kita-senju", notBefore: 21 * 60, excluded: new Set(["metroHibiya"]) });
    expect(legs).toBeNull();
  });

  it("returns null when the last train has gone", () => {
    expect(planLastConnection({ trains: weekday, from: "shibuya", to: "kita-senju", notBefore: 23 * 60 + 42 })).toBeNull();
  });

  it("a direct trip needs no change", () => {
    const legs = planLastConnection({ trains: weekday, from: "omotesando", to: "ginza", notBefore: 22 * 60 })!;
    expect(legs).toHaveLength(1);
    expect(legs[0]).toMatchObject({ line: "metroGinza", departs: 23 * 60 + 43, arrives: 23 * 60 + 57 });
  });
});

describe("LastTrainService", () => {
  it("uses the JST service day (after midnight is still last night)", () => {
    expect(serviceDay(jst(23, 0))).toMatchObject({ date: "2026-12-18", dayType: "weekday" });
    expect(serviceDay(jst(0, 30, 19))).toMatchObject({ date: "2026-12-18", dayType: "weekday" });
    expect(serviceDay(jst(22, 0, 19))).toMatchObject({ date: "2026-12-19", dayType: "saturday" });
    expect(serviceDay(jst(22, 0, 20))).toMatchObject({ date: "2026-12-20", dayType: "holiday" });
  });

  it("answers the scheduled last connection with leaveBy before the first departure", async () => {
    const now = jst(21, 0);
    const { svc } = service(now);
    const r = await svc.lastTrain("shibuya", "kita-senju", now);
    expect(r.ok).toBe(true);
    if (!r.ok) return;
    expect(r.body.legs).toEqual([
      { line: "metroGinza", from: "shibuya", to: "ueno", departs: jst(23, 41).toISOString(), arrives: jst(24, 10).toISOString(), trainNumber: "A2341", delayMin: 0 },
      { line: "metroHibiya", from: "ueno", to: "kita-senju", departs: jst(24, 14).toISOString(), arrives: jst(24, 21).toISOString(), trainNumber: "B0014", delayMin: 0 },
    ]);
    expect(r.body.leaveBy).toBe(jst(23, 38).toISOString());
    expect(r.body.live).toEqual({ delayed: false, lostConnection: false, scheduledLeaveBy: null, note: null });
    expect(r.body.source).toBe("odpt");
    expect(r.body.serviceDate).toBe("2026-12-18");
  });

  it("adjusts for a live delay: earlier train, earlier leaveBy, a note", async () => {
    const now = jst(23, 0);
    const { svc } = service(now, [status("metroGinza", "delayed", 5, now)]);
    const r = await svc.lastTrain("shibuya", "kita-senju", now);
    if (!r.ok) throw new Error("expected a connection");
    expect(r.body.legs[0]!.departs).toBe(jst(23, 28).toISOString());
    expect(r.body.leaveBy).toBe(jst(23, 25).toISOString());
    expect(r.body.live.delayed).toBe(true);
    expect(r.body.live.lostConnection).toBe(true);
    expect(r.body.live.scheduledLeaveBy).toBe(jst(23, 38).toISOString());
    expect(r.body.live.note).toContain("take the 23:28");
  });

  it("ignores stale statuses (fail safe: timetable only)", async () => {
    const now = jst(23, 0);
    const { svc } = service(now, [status("metroGinza", "delayed", 5, new Date(now.getTime() - 30 * 60_000))]);
    const r = await svc.lastTrain("shibuya", "kita-senju", now);
    if (!r.ok) throw new Error("expected a connection");
    expect(r.body.legs[0]!.departs).toBe(jst(23, 41).toISOString());
  });

  it("a suspended line with no way around answers no_connection, never the timetable", async () => {
    const now = jst(23, 0);
    const { svc } = service(now, [status("metroHibiya", "suspended", null, now)]);
    expect(await svc.lastTrain("shibuya", "kita-senju", now)).toEqual({ ok: false, error: "no_connection" });
  });

  it("uses the Saturday/holiday timetable on Saturdays", async () => {
    const now = jst(21, 0, 19);
    const { svc } = service(now);
    const r = await svc.lastTrain("shibuya", "ginza", now);
    if (!r.ok) throw new Error("expected a connection");
    expect(r.body.legs[0]!.departs).toBe(jst(23, 35, 19).toISOString());
  });

  it("reaches stations served only by station timetables", async () => {
    const now = jst(21, 0);
    const { svc } = service(now);
    const r = await svc.lastTrain("roppongi", "kokuritsu-kyogijo", now);
    if (!r.ok) throw new Error("expected a connection");
    expect(r.body.legs).toHaveLength(1);
    expect(r.body.legs[0]).toMatchObject({ line: "toeiOedo", departs: jst(24, 10).toISOString() });
  });

  it("fails soft: unknown stations, failing feeds and no key", async () => {
    const now = jst(21, 0);
    expect(await service(now).svc.lastTrain("shibuya", "hakata", now)).toEqual({ ok: false, error: "no_timetable" });
    // Hibiya feed down: Kita-senju is unknown tonight.
    expect(await service(now, [], { failHibiya: true }).svc.lastTrain("shibuya", "kita-senju", now)).toEqual({ ok: false, error: "no_timetable" });
    // Without a consumer key the keyed (Metro) railways are not even requested.
    const keyless = service(now, [], {}, null);
    expect(await keyless.svc.lastTrain("shibuya", "ginza", now)).toEqual({ ok: false, error: "no_timetable" });
    expect(keyless.urls.every((u) => u.startsWith("https://api-public.odpt.org/"))).toBe(true);
  });

  it("answers no_connection once the last train has gone", async () => {
    const now = jst(0, 30, 19);
    const { svc } = service(now);
    expect(await svc.lastTrain("shibuya", "kita-senju", now)).toEqual({ ok: false, error: "no_connection" });
  });

  it("caches timetables between requests", async () => {
    const now = jst(21, 0);
    const { svc, urls } = service(now);
    await svc.lastTrain("shibuya", "kita-senju", now);
    const first = urls.length;
    await svc.lastTrain("shibuya", "ginza", now);
    expect(urls.length).toBe(first);
  });
});

describe("GET /v1/last-train", () => {
  const now = jst(21, 0);
  const app = () =>
    createApp({
      aggregator: { getAll: async () => ({ generatedAt: now.toISOString(), lines: [] }), get: async () => status("metroGinza", "normal", null, now) },
      store: new InMemoryDeviceStore(),
      now: () => now,
      lastTrain: service(now).svc,
    });

  it("200 with the chain", async () => {
    const res = await app().request(`/v1/last-train?from=shibuya&to=kita-senju&at=${encodeURIComponent(now.toISOString())}`);
    expect(res.status).toBe(200);
    const body = (await res.json()) as { legs: unknown[]; leaveBy: string; source: string; live: { delayed: boolean } };
    expect(body.legs).toHaveLength(2);
    expect(body.leaveBy).toBe(jst(23, 38).toISOString());
    expect(body.source).toBe("odpt");
    expect(body.live.delayed).toBe(false);
  });

  it("400 on bad input, 404 no_timetable for unknown stations", async () => {
    expect((await app().request("/v1/last-train?from=Shibuya&to=ginza")).status).toBe(400);
    expect((await app().request("/v1/last-train?from=ginza&to=ginza")).status).toBe(400);
    expect((await app().request("/v1/last-train?from=shibuya&to=ginza&at=2030-01-01T00:00:00Z")).status).toBe(400);
    const res = await app().request("/v1/last-train?from=shibuya&to=hakata");
    expect(res.status).toBe(404);
    expect(await res.json()).toEqual({ error: "no_timetable" });
  });

  it("404 when the service is not configured", async () => {
    const plain = createApp({ aggregator: { getAll: async () => ({ generatedAt: "", lines: [] }), get: async () => status("metroGinza", "normal", null, now) }, store: new InMemoryDeviceStore() });
    expect((await plain.request("/v1/last-train?from=shibuya&to=ginza")).status).toBe(404);
  });
});
