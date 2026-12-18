import { readFileSync } from "node:fs";
import { Hono } from "hono";
import { describe, expect, it } from "vitest";
import { JR_FARE_BANDS, JR_KM_CHAINS, JR_STATIONS, jrBand, jrFare, jrShortestKm, passFromMonthly } from "../src/fares/jr.js";
import { ODPT_FARE_OPERATORS, odptNameCandidates, PRIVATE_STATIONS, pickFare, stationKey } from "../src/fares/odpt.js";
import { registerFareRoutes } from "../src/fares/routes.js";
import { FaresService, isFareStation } from "../src/fares/service.js";
import { POSITION_STATIONS } from "../src/positions/stations.js";

const fixture = (name: string): unknown => JSON.parse(readFileSync(new URL(`./fixtures/odpt-fares/${name}`, import.meta.url), "utf8"));
const metroShibuya = fixture("metro-from-shibuya.json");
const toeiNihombashi = fixture("toei-from-nihombashi.json");

/** Serves the fixtures like api.odpt.org / api-public.odpt.org; records the URLs. */
function fakeOdpt(opts: { fail?: boolean } = {}) {
  const urls: string[] = [];
  const fetchImpl = async (input: string): Promise<Response> => {
    urls.push(input);
    if (opts.fail) return new Response("boom", { status: 503 });
    const from = new URL(input).searchParams.get("odpt:fromStation");
    const json = (body: unknown) => new Response(JSON.stringify(body), { status: 200, headers: { "content-type": "application/json" } });
    if (from === "odpt.Station:TokyoMetro.Ginza.Shibuya") return json(metroShibuya);
    if (from === "odpt.Station:Toei.Asakusa.Nihombashi") return json(toeiNihombashi);
    return json([]);
  };
  return { fetchImpl, urls };
}

const quiet = { warn: () => {} };
const now = () => new Date("2026-12-18T12:00:00Z");

describe("JR km graph", () => {
  it("covers every JR East station of the position map (catalog ids)", () => {
    const jrLines = Object.entries(POSITION_STATIONS).filter(([l]) => !l.startsWith("metro") && !l.startsWith("toei"));
    const missing = jrLines.flatMap(([, stations]) => stations.filter((s) => !JR_STATIONS.has(s)));
    expect([...new Set(missing)]).toEqual([]);
  });

  it("chains are monotone in km and use only catalog stations", () => {
    const all = new Set<string>(Object.values(POSITION_STATIONS).flat());
    for (const chain of JR_KM_CHAINS) {
      for (let i = 1; i < chain.stations.length; i++) expect(chain.stations[i]![1]).toBeGreaterThan(chain.stations[i - 1]![1]);
      for (const [s] of chain.stations) expect(all.has(s), `${chain.name}: ${s}`).toBe(true);
    }
  });

  it("finds the shortest route across lines", () => {
    expect(jrShortestKm("tokyo", "shinjuku")).toBe(10.3); // Chūō line, not via the Yamanote loop
    expect(jrShortestKm("tokyo", "yokohama")).toBe(28.8);
    expect(jrShortestKm("shinjuku", "tokyo")).toBe(jrShortestKm("tokyo", "shinjuku"));
    // Shibuya–Ueno: Yamanote to Yoyogi (2.7), Chūō to Ochanomizu (7.0), Sōbu branch to Akihabara (0.9), Tōhoku to Ueno (1.6);
    // shorter than the east side via Shinagawa (7.2 + 6.8 + 3.6).
    expect(jrShortestKm("shibuya", "ueno")).toBe(12.2);
    expect(jrShortestKm("tokyo", "nowhere")).toBeNull();
  });

  it("bands round km up and stop beyond the table", () => {
    expect(jrBand(0.4)?.maxKm).toBe(3);
    expect(jrBand(3)?.maxKm).toBe(3);
    expect(jrBand(3.1)?.maxKm).toBe(6);
    expect(jrBand(10.3)?.maxKm).toBe(15);
    expect(jrBand(500)).toBeNull();
    for (let i = 1; i < JR_FARE_BANDS.length; i++) {
      const [a, b] = [JR_FARE_BANDS[i - 1]!, JR_FARE_BANDS[i]!];
      expect(b.ticket).toBeGreaterThan(a.ticket);
      expect(b.ic).toBeGreaterThan(a.ic);
      expect(b.pass1m).toBeGreaterThan(a.pass1m);
      expect(b.ic).toBeLessThanOrEqual(b.ticket);
    }
  });

  it("prices a pass with the 3- and 6-month multipliers", () => {
    expect(passFromMonthly(10_000)).toEqual({ oneMonth: 10_000, threeMonths: 28_500, sixMonths: 54_000 });
    expect(passFromMonthly(6_640).threeMonths).toBe(18_920);
    const f = jrFare("tokyo", "shinjuku")!;
    expect(f).toMatchObject({ km: 10.3, ticketFare: 260, icFare: 253 });
    expect(f.commuterPass.oneMonth).toBe(7700);
  });
});

describe("ODPT RailwayFare parsing", () => {
  it("picks the destination's cheapest fare and skips junk", () => {
    expect(pickFare(metroShibuya, "ueno")).toEqual({ ticketFare: 260, icFare: 252 });
    expect(pickFare(metroShibuya, "ginza")).toEqual({ ticketFare: 210, icFare: 209 });
    expect(pickFare(metroShibuya, "nihombashi")).toEqual({ ticketFare: 210, icFare: 209 });
    expect(pickFare(metroShibuya, "kanda")).toBeNull(); // ticketFare is not a number
    expect(pickFare({ not: "an array" }, "ueno")).toBeNull();
    expect(pickFare([], "ueno")).toBeNull();
  });

  it("spells station ids the way ODPT does", () => {
    expect(odptNameCandidates("akasaka-mitsuke")).toEqual(["AkasakaMitsuke"]);
    expect(odptNameCandidates("nihombashi")).toEqual(["Nihombashi", "Nihonbashi"]);
    expect(stationKey("odpt.Station:Toei.Asakusa.Nihonbashi")).toBe(stationKey("nihombashi"));
    expect(stationKey("odpt.Station:TokyoMetro.Chiyoda.Ootemachi")).toBe(stationKey("otemachi"));
  });

  it("private-line station lists match the iOS StationCatalog", () => {
    const swift = readFileSync(new URL("../../ios/Shinkansleep/Core/StationCatalog.swift", import.meta.url), "utf8");
    for (const [line, stations] of Object.entries(PRIVATE_STATIONS)) {
      const m = new RegExp(`\\.${line}: \\[([^\\]]*)\\]`).exec(swift);
      expect(m, line).not.toBeNull();
      const parsed = [...m![1]!.matchAll(/"([^"]+)"/g)].map((x) => x[1]);
      expect(parsed, line).toEqual(stations);
    }
  });
});

describe("FaresService", () => {
  it("answers JR and Metro options for Shibuya–Ueno, cheapest first", async () => {
    const odpt = fakeOdpt();
    const svc = new FaresService({ fetchImpl: odpt.fetchImpl, consumerKey: "k", now, logger: quiet });
    const r = await svc.fares("shibuya", "ueno");
    expect(r.ok).toBe(true);
    if (!r.ok) return;
    expect(r.body.options.map((o) => o.id)).toEqual(["tokyo-metro", "jr-east"]);
    const metro = r.body.options[0]!;
    expect(metro).toMatchObject({ operator: "TokyoMetro", lines: ["metroGinza"], ticketFare: 260, icFare: 252, source: "odpt", estimate: true, distanceKm: null });
    expect(metro.commuterPass).toEqual(passFromMonthly(9590));
    const jr = r.body.options[1]!;
    expect(jr).toMatchObject({ operator: "JR-East", source: "table", estimate: true, lines: ["yamanote"] });
    expect(jr.distanceKm).toBe(jrShortestKm("shibuya", "ueno"));
    expect(r.body.notes.length).toBeGreaterThan(0);
    expect(r.body.generatedAt).toBe("2026-12-18T12:00:00.000Z");
    // The key goes to the keyed API only; Toei (keyless) was never asked: Shibuya has no Toei line.
    expect(odpt.urls.every((u) => u.startsWith("https://api.odpt.org/api/v4/odpt:RailwayFare?"))).toBe(true);
  });

  it("asks from the destination when the origin has no data (fares are symmetric)", async () => {
    const odpt = fakeOdpt();
    const svc = new FaresService({ fetchImpl: odpt.fetchImpl, consumerKey: null, now, logger: quiet });
    const r = await svc.fares("asakusa", "nihombashi");
    expect(r.ok).toBe(true);
    if (!r.ok) return;
    const toei = r.body.options.find((o) => o.id === "toei")!;
    expect(toei).toMatchObject({ ticketFare: 220, icFare: 220, lines: ["toeiAsakusa"], commuterPass: passFromMonthly(8300) });
    // No key: Metro (Asakusa and Nihombashi are both on the Ginza line) is skipped, never fetched.
    expect(r.body.options.some((o) => o.id === "tokyo-metro")).toBe(false);
    expect(odpt.urls.every((u) => u.startsWith("https://api-public.odpt.org/"))).toBe(true);
  });

  it("fails soft: ODPT down leaves the JR option", async () => {
    const svc = new FaresService({ fetchImpl: fakeOdpt({ fail: true }).fetchImpl, consumerKey: "k", now, logger: quiet });
    const r = await svc.fares("shibuya", "ueno");
    expect(r.ok && r.body.options.map((o) => o.id)).toEqual(["jr-east"]);
  });

  it("no_fare when nothing prices the pair, unknown_station for unknown slugs", async () => {
    const svc = new FaresService({ fetchImpl: fakeOdpt({ fail: true }).fetchImpl, consumerKey: "k", now, logger: quiet });
    expect(await svc.fares("ginza", "ueno-hirokoji")).toEqual({ ok: false, error: "no_fare" });
    expect(await svc.fares("atlantis", "tokyo")).toEqual({ ok: false, error: "unknown_station" });
    expect(isFareStation("tokyo")).toBe(true);
    expect(isFareStation("yokohama")).toBe(true);
    expect(isFareStation("atlantis")).toBe(false);
  });

  it("caches ODPT answers", async () => {
    const odpt = fakeOdpt();
    const svc = new FaresService({ fetchImpl: odpt.fetchImpl, consumerKey: "k", now, logger: quiet });
    await svc.fares("shibuya", "ueno");
    const n = odpt.urls.length;
    await svc.fares("shibuya", "ueno");
    await svc.fares("shibuya", "ginza");
    expect(odpt.urls.length).toBe(n);
  });

  it("every operator's railways map to app lines with station lists", () => {
    for (const op of ODPT_FARE_OPERATORS) for (const line of Object.values(op.railways)) expect(PRIVATE_STATIONS[line] ?? (POSITION_STATIONS as Record<string, readonly string[]>)[line], line).toBeDefined();
  });
});

describe("GET /v1/fares", () => {
  const app = () => {
    const a = new Hono();
    registerFareRoutes(a, { fares: new FaresService({ fetchImpl: fakeOdpt().fetchImpl, consumerKey: "k", now, logger: quiet }) });
    return a;
  };

  it("200 with options", async () => {
    const res = await app().request("/v1/fares?from=tokyo&to=yokohama");
    expect(res.status).toBe(200);
    const body = (await res.json()) as { from: string; to: string; options: Array<{ id: string; distanceKm: number }> };
    expect(body.from).toBe("tokyo");
    expect(body.options[0]).toMatchObject({ id: "jr-east", distanceKm: 28.8 });
    expect(res.headers.get("cache-control")).toContain("max-age");
  });

  it("400 for bad or equal stations, 404 for unknown ones", async () => {
    expect((await app().request("/v1/fares?from=Tokyo&to=yokohama")).status).toBe(400);
    expect((await app().request("/v1/fares?from=tokyo")).status).toBe(400);
    expect((await app().request("/v1/fares?from=tokyo&to=tokyo")).status).toBe(400);
    const res = await app().request("/v1/fares?from=tokyo&to=atlantis");
    expect(res.status).toBe(404);
    expect(await res.json()).toEqual({ error: "unknown_station" });
  });

  it("404 when the service throws", async () => {
    const a = new Hono();
    registerFareRoutes(a, { fares: { fares: async () => { throw new Error("boom"); } } });
    const res = await a.request("/v1/fares?from=tokyo&to=shinjuku");
    expect(res.status).toBe(404);
  });
});
