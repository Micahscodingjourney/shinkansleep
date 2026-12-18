import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { Hono } from "hono";
import { describe, expect, it } from "vitest";
import { createApp } from "../src/app.js";
import { HistoryRecorder } from "../src/history/recorder.js";
import { MemoryHistoryStore } from "../src/history/store.js";
import { LineGeometry, parseOdptRailways, parseOdptTrains } from "../src/positions/odpt.js";
import { registerPositionRoutes } from "../src/positions/routes.js";
import { ODPT_KEYED_BASE, ODPT_PUBLIC_BASE, PositionService, positionsConfig } from "../src/positions/service.js";
import { catalogStation, POSITION_LINES, POSITION_STATIONS, STATION_NAMES } from "../src/positions/stations.js";
import type { LineSnapshot, PositionsResponse } from "../src/positions/types.js";
import { InMemoryDeviceStore } from "../src/store/devices.js";
import { quiet, status } from "./helpers.js";

const here = dirname(fileURLToPath(import.meta.url));
const fixture = (name: string) => JSON.parse(readFileSync(join(here, "fixtures/odpt", name), "utf8")) as unknown;
const NOW = Date.parse("2026-12-18T07:00:45+09:00");

/** Fake ODPT: serves fixtures by (host, type, operator); records every URL. */
function fakeOdpt(files: Record<string, string | (() => Response)>) {
  const calls: string[] = [];
  const fetchImpl = async (input: string) => {
    calls.push(input);
    const u = new URL(input);
    const key = `${u.host}|${u.pathname.split("/").pop()}|${u.searchParams.get("odpt:operator")}`;
    const f = files[key];
    if (!f) return new Response("not found", { status: 404 });
    if (typeof f === "function") return f();
    return new Response(readFileSync(join(here, "fixtures/odpt", f), "utf8"), { status: 200, headers: { "content-type": "application/json" } });
  };
  return { fetchImpl, calls };
}

const KEYED = new URL(ODPT_KEYED_BASE).host;
const PUBLIC = new URL(ODPT_PUBLIC_BASE).host;
const METRO_FILES = {
  [`${KEYED}|odpt:Train|odpt.Operator:TokyoMetro`]: "metro-train.json",
  [`${KEYED}|odpt:Railway|odpt.Operator:TokyoMetro`]: "metro-railway.json",
  [`${PUBLIC}|odpt:Train|odpt.Operator:JR-East`]: "jreast-train.json",
  [`${PUBLIC}|odpt:Railway|odpt.Operator:JR-East`]: "jreast-railway.json",
};

describe("station table mirrors the iOS StationCatalog", () => {
  it("has exactly the catalog's sequence for every position line", () => {
    const swift = readFileSync(join(here, "../../ios/Shinkansleep/Core/StationCatalog.swift"), "utf8");
    const body = swift.slice(swift.indexOf("ownTrackSequences: [ShinkansenLine: [String]] = ["));
    for (const line of POSITION_LINES) {
      const m = new RegExp(`\\.${line}:\\s*\\[([^\\]]*)\\]`).exec(body);
      expect(m, line).not.toBeNull();
      const ids = [...m![1]!.matchAll(/"([^"]+)"/g)].map((x) => x[1]);
      expect([...POSITION_STATIONS[line]], line).toEqual(ids);
    }
    // No through-running prefixes exist for these lines (they would precede the own track in `sequences`).
    const prefixes = swift.slice(swift.indexOf("throughPrefixes"), swift.indexOf("linePriority"));
    for (const line of POSITION_LINES) expect(prefixes.includes(`.${line}:`), line).toBe(false);
    expect(POSITION_LINES).toHaveLength(31);
  });

  it("has an English name for every station", () => {
    for (const line of POSITION_LINES) for (const id of POSITION_STATIONS[line]) expect(STATION_NAMES[id], id).toBeTruthy();
  });

  it("maps ODPT station ids to catalog ids, including Hepburn variants", () => {
    expect(catalogStation("metroGinza", "odpt.Station:TokyoMetro.Ginza.AoyamaItchome")).toBe("aoyama-itchome");
    expect(catalogStation("metroGinza", "odpt.Station:TokyoMetro.Ginza.Nihonbashi")).toBe("nihombashi");
    expect(catalogStation("metroGinza", "odpt.Station:TokyoMetro.Ginza.Shinbashi")).toBe("shimbashi");
    expect(catalogStation("keiyo", "JR-East.Keiyo.KaihinMakuhari")).toBe("kaihimmakuhari");
    expect(catalogStation("yamanote", "JR-East.Yamanote.TakanawaGateway")).toBe("takanawa-gateway");
    expect(catalogStation("toeiOedo", "Toei.Oedo.ShinjukuNishiguchi")).toBe("shinjuku-nishiguchi");
    // Per line: Kamata is on Keihin-Tōhoku, not on the Ginza line.
    expect(catalogStation("metroGinza", "TokyoMetro.Ginza.Kamata")).toBeNull();
    expect(catalogStation("metroMarunouchi", "TokyoMetro.Marunouchi.ShinNakano")).toBeNull();
  });
});

describe("ODPT parsing", () => {
  it("parses odpt:Train, skipping malformed items and other railways", () => {
    const trains = parseOdptTrains(fixture("metro-train.json"));
    expect(trains.map((t) => t.trainNumber)).toEqual(["A0701", "A0655", "B0632", "A0612", "B0611"]);
    const t = trains[1]!;
    expect(t).toMatchObject({
      railway: "TokyoMetro.Ginza", line: "metroGinza", fromStation: "TokyoMetro.Ginza.Omotesando", toStation: "TokyoMetro.Ginza.Gaiemmae",
      railDirection: "TokyoMetro.Asakusa", delaySec: 120, destination: ["TokyoMetro.Ginza.Asakusa"],
    });
    expect(trains[2]!.delaySec).toBeNull();
    expect(() => parseOdptTrains({ error: "x" })).toThrow();
  });

  it("parses odpt:Railway station orders", () => {
    const r = parseOdptRailways(fixture("metro-railway.json"));
    expect(r.map((x) => x.railway)).toEqual(["TokyoMetro.Ginza", "TokyoMetro.Marunouchi", "TokyoMetro.MarunouchiBranch"]);
    expect(r[0]!.order).toHaveLength(19);
    expect(r[0]!.ascending).toBe("TokyoMetro.Asakusa");
  });
});

describe("projection onto the catalog line", () => {
  const trains = parseOdptTrains([...(fixture("metro-train.json") as unknown[]), ...(fixture("jreast-train.json") as unknown[])]);
  const byNum = (n: string) => trains.find((t) => t.trainNumber === n)!;

  it("places Ginza trains at and between catalog stations with their direction", () => {
    const g = new LineGeometry("metroGinza");
    const atShibuya = g.project(byNum("A0701"), NOW)!;
    expect(atShibuya.position).toMatchObject({ line: "metroGinza", trainNumber: "A0701", fromStation: "shibuya", toStation: null, direction: "ascending", delaySec: 0 });
    expect(atShibuya.terminal).toBe(true); // origin layover
    expect(atShibuya.position.observedAt).toBe("2026-12-17T22:00:31.000Z");
    const between = g.project(byNum("A0655"), NOW)!;
    expect(between.position).toMatchObject({ fromStation: "omotesando", toStation: "gaiemmae", direction: "ascending", delaySec: 120 });
    expect(between.pos).toBe(1.5);
    expect(between.terminal).toBe(false);
    // At a station with only the rail direction (named after the terminal Shibuya) to go by.
    const ueno = g.project({ ...byNum("B0632"), destination: [] }, NOW)!;
    expect(ueno.position).toMatchObject({ fromStation: "ueno", toStation: null, direction: "descending" });
  });

  it("places stations missing from the catalog through odpt:Railway, and drops what it cannot place", () => {
    const g = new LineGeometry("metroMarunouchi");
    expect(g.project(byNum("A0612"), NOW)).toBeNull(); // Shin-Nakano / Higashi-Kōenji unknown without railway data
    for (const r of parseOdptRailways(fixture("metro-railway.json"))) if (r.line === "metroMarunouchi") g.addRailway(r);
    const t = g.project(byNum("A0612"), NOW)!;
    expect(t.position).toMatchObject({ fromStation: "nakano-sakaue", toStation: "minami-asagaya", direction: "ascending", delaySec: 60 });
    expect(g.project(byNum("B0611"), NOW)).toBeNull(); // branch line: only Nakano-sakaue is in the catalog
  });

  it("wraps around the Yamanote loop and reads JR direction names", () => {
    const g = new LineGeometry("yamanote");
    const wrap = g.project(byNum("0701G"), NOW)!;
    expect(wrap.position).toMatchObject({ fromStation: "yurakucho", toStation: "tokyo", direction: "ascending" });
    expect(wrap.pos).toBeCloseTo(29.5);
    const outer = g.project(byNum("0650G"), NOW)!;
    expect(outer.position).toMatchObject({ fromStation: "shinagawa", toStation: null, direction: "descending" });
    expect(outer.terminal).toBe(false); // loops have no ends
  });

  it("interpolates a Keihin-Tōhoku train between non-catalog Ōmori and Kamata", () => {
    const g = new LineGeometry("keihinTohoku");
    for (const r of parseOdptRailways(fixture("jreast-railway.json"))) g.addRailway(r);
    const t = g.project(byNum("611B"), NOW)!;
    expect(t.position).toMatchObject({ fromStation: "oimachi", toStation: "kamata", direction: "ascending" });
    const stations = POSITION_STATIONS.keihinTohoku as readonly string[];
    expect(t.pos).toBeGreaterThan(stations.indexOf("oimachi"));
    expect(t.pos).toBeLessThan(stations.indexOf("kamata"));
  });
});

describe("PositionService and GET /v1/positions/:line", () => {
  function setup(opts: { key?: string | null; files?: Record<string, string | (() => Response)>; onSnapshot?: (s: LineSnapshot[]) => void } = {}) {
    let t = NOW;
    const odpt = fakeOdpt(opts.files ?? METRO_FILES);
    const service = new PositionService({ consumerKey: opts.key === undefined ? "k".repeat(32) : opts.key, fetchImpl: odpt.fetchImpl, now: () => t, logger: quiet, onSnapshot: opts.onSnapshot });
    const app = createApp({ aggregator: { getAll: async () => ({ generatedAt: "", lines: [] }), get: async () => status("metroGinza", "normal") }, store: new InMemoryDeviceStore() });
    registerPositionRoutes(app as unknown as Hono, { positions: service, anomalies: { latest: (line) => ({ line: line as never, generatedAt: new Date(t).toISOString(), signal: null }) } });
    return { service, app, odpt, advance: (ms: number) => (t += ms) };
  }

  it("serves the spec shape with catalog stations, 30 s cache", async () => {
    const { app, odpt } = setup();
    const res = await app.request("/v1/positions/metroGinza");
    expect(res.status).toBe(200);
    expect(res.headers.get("cache-control")).toBe("public, max-age=30");
    const body = (await res.json()) as PositionsResponse;
    expect(Object.keys(body).sort()).toEqual(["line", "observedAt", "source", "stations", "trains"]);
    expect(body.line).toBe("metroGinza");
    expect(body.source).toBe("odpt");
    expect(body.stations).toEqual([...POSITION_STATIONS.metroGinza]);
    expect(body.trains).toHaveLength(3);
    expect(Object.keys(body.trains[0]!).sort()).toEqual(["delaySec", "direction", "fromStation", "line", "observedAt", "toStation", "trainNumber"]);
    for (const tr of body.trains) {
      expect(body.stations).toContain(tr.fromStation);
      if (tr.toStation) expect(body.stations).toContain(tr.toStation);
    }
    expect(body.observedAt).toBe("2026-12-17T22:00:31.000Z");
    // The key goes to the keyed API only.
    expect(odpt.calls.every((u) => new URL(u).searchParams.has("acl:consumerKey") === u.startsWith(ODPT_KEYED_BASE))).toBe(true);

    const trainCalls = () => odpt.calls.filter((u) => u.includes("odpt:Train")).length;
    const before = trainCalls();
    await app.request("/v1/positions/metroGinza");
    expect(trainCalls()).toBe(before); // within 30 s: cached
  });

  it("404 unsupported_line for lines without a position feed", async () => {
    const { app } = setup();
    for (const line of ["tokaido", "tokyuToyoko", "nope"]) {
      const res = await app.request(`/v1/positions/${line}`);
      expect(res.status).toBe(404);
      expect(await res.json()).toEqual({ error: "unsupported_line" });
      expect((await app.request(`/v1/anomalies/${line}`)).status).toBe(404);
    }
    // Tokyo Metro's odpt:Train is keyed only: no key, no feed.
    const noKey = setup({ key: null });
    expect((await noKey.app.request("/v1/positions/metroGinza")).status).toBe(404);
    expect((await noKey.app.request("/v1/positions/yamanote")).status).toBe(200);
  });

  it("fails soft: an unreachable feed gives an empty train list, never an error", async () => {
    const { app } = setup({ files: { [`${KEYED}|odpt:Train|odpt.Operator:TokyoMetro`]: () => new Response("{}", { status: 503 }) } });
    const res = await app.request("/v1/positions/metroHibiya");
    expect(res.status).toBe(200);
    const body = (await res.json()) as PositionsResponse;
    expect(body.trains).toEqual([]);
    expect(body.stations[0]).toBe("naka-meguro");
  });

  it("falls back to the keyed API when the public centre fails", async () => {
    const files = { [`${KEYED}|odpt:Train|odpt.Operator:JR-East`]: "jreast-train.json" };
    const { app, odpt } = setup({ files });
    const body = (await (await app.request("/v1/positions/yamanote")).json()) as PositionsResponse;
    expect(body.trains.map((t) => t.trainNumber).sort()).toEqual(["0650G", "0701G"]);
    expect(odpt.calls.some((u) => u.startsWith(ODPT_PUBLIC_BASE))).toBe(true);
  });

  it("hands fresh snapshots to the detector and pauses on a frozen feed", async () => {
    const seen: LineSnapshot[][] = [];
    const s = setup({ onSnapshot: (x) => void seen.push(x) });
    await s.service.refreshAll();
    expect(seen.length).toBe(2); // Metro and JR East
    const ginza = seen.flat().find((x) => x.line === "metroGinza")!;
    expect(ginza.trains).toHaveLength(3);

    // A feed whose newest dc:date is far behind the clock (and has >= 10 trains) is frozen: no snapshot.
    const many = Array.from({ length: 12 }, (_, i) => ({
      "dc:date": "2026-12-18T06:40:00+09:00", "odpt:railway": "odpt.Railway:JR-East.Yamanote", "odpt:trainNumber": `${i}G`,
      "odpt:railDirection": "odpt.RailDirection:InnerLoop", "odpt:fromStation": `odpt.Station:JR-East.Yamanote.${["Tokyo", "Kanda", "Ueno", "Shibuya"][i % 4]}`, "odpt:toStation": null,
    }));
    const frozenSeen: LineSnapshot[][] = [];
    const f = setup({ files: { [`${PUBLIC}|odpt:Train|odpt.Operator:JR-East`]: () => new Response(JSON.stringify(many)) }, key: null, onSnapshot: (x) => void frozenSeen.push(x) });
    await f.service.refreshAll();
    expect(frozenSeen).toHaveLength(0);
  });

  it("is the recorder's PositionSource: operator ids into train_positions, stored on change", async () => {
    const s = setup();
    await s.service.refreshAll();
    const rows = s.service.latestPositions();
    expect(rows.find((r) => r.trainId === "A0655")).toEqual({
      line: "metroGinza", source: "odpt", trainId: "A0655", direction: "down", fromStation: "TokyoMetro.Ginza.Omotesando", toStation: "TokyoMetro.Ginza.Gaiemmae", delayMinutes: 2,
    });
    const store = new MemoryHistoryStore();
    let t = NOW;
    const recorder = new HistoryRecorder(store, { getAll: async () => ({ generatedAt: "", lines: [] }) }, { now: () => new Date(t), logger: quiet });
    recorder.addPositionSource(s.service);
    const first = await recorder.runOnce();
    expect(first.positions).toBe(rows.length);
    t += 60_000;
    expect((await recorder.runOnce()).positions).toBe(0); // unchanged → not stored again
    t += 31 * 60_000;
    s.advance(31 * 60_000 + 60_000);
    // Feed older than 2 min is not recorded at all.
    expect((await recorder.runOnce()).positions).toBe(0);
    const stored = await store.queryPositions({ from: new Date(NOW - 1), to: new Date(t + 1), limit: 100 });
    expect(stored).toHaveLength(rows.length);
    expect(stored[0]!.observedAt).toBe(new Date(NOW).toISOString());
  });

  it("reads POSITIONS_INTERVAL_MS", () => {
    expect(positionsConfig({}).intervalMs).toBe(60_000);
    expect(positionsConfig({ POSITIONS_INTERVAL_MS: "0" }).intervalMs).toBe(0);
    expect(positionsConfig({ POSITIONS_INTERVAL_MS: "junk" }).intervalMs).toBe(60_000);
  });
});
