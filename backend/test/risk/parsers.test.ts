import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { describe, expect, it } from "vitest";
import { LINE_PREFECTURES, PREFECTURES, RISK_PREFECTURE_CODES, RISK_POINTS, riskPointKeys } from "../../src/risk/areas.js";
import { isActiveStatus, JMA_WARNING_URL, JmaWarningsClient, parseJmaWarnings, warningLabel } from "../../src/risk/jma.js";
import { P2P_QUAKE_URL, P2PQuakeClient, p2pTimeToIso, parseP2PQuakes, quakeFlagFor, shindoLabel } from "../../src/risk/quake.js";
import { LINE_THRESHOLDS } from "../../src/risk/thresholds.js";
import { riskForecastUrl, windowWeather } from "../../src/risk/weather.js";
import { LINES } from "../../src/types.js";
import { quiet } from "../helpers.js";

const here = dirname(fileURLToPath(import.meta.url));
const fixture = (name: string) => JSON.parse(readFileSync(join(here, "../fixtures/risk", name), "utf8")) as unknown;
const json = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status, headers: { "Content-Type": "application/json" } });

describe("line tables", () => {
  it("cover all 49 lines with known prefectures, points and sourced thresholds", () => {
    const keys = new Set(RISK_POINTS.map((p) => p.key));
    for (const l of LINES) {
      expect(LINE_PREFECTURES[l].length).toBeGreaterThan(0);
      for (const c of LINE_PREFECTURES[l]) expect(PREFECTURES[c]).toBeDefined();
      for (const k of riskPointKeys(l)) expect(keys.has(k)).toBe(true);
      const t = LINE_THRESHOLDS[l];
      expect(t.windStopMs).toBeGreaterThan(t.windSlowMs);
      expect(t.exposure).toBeGreaterThanOrEqual(0);
      expect(t.exposure).toBeLessThanOrEqual(1);
      expect(t.source.length).toBeGreaterThan(10);
    }
    expect(LINE_THRESHOLDS.keiyo).toMatchObject({ windSlowMs: 20, windStopMs: 25, exposure: 1 });
    expect(RISK_PREFECTURE_CODES).toContain("120000");
    expect(new Set(RISK_POINTS.map((p) => p.key)).size).toBe(RISK_POINTS.length);
  });
});

describe("JMA bosai warnings", () => {
  it("reads active advisories from the first area type and ignores lifted / irrelevant ones", () => {
    const w = parseJmaWarnings("120000", fixture("jma-warning-120000.json"))!;
    expect(w.reportedAt).toBe("2026-12-18T07:42:00.000Z");
    // 15 strong wind advisory (発表 + 継続, once); 14 thunder and 16 waves are not train-relevant; 05 解除; 10 解除.
    expect(w.warnings.map((x) => x.code)).toEqual(["15"]);
    expect(w.warnings[0]).toMatchObject({ kind: "wind", level: 1, en: "Strong wind advisory", ja: "強風注意報" });
    expect(warningLabel(w.warnings[0]!)).toBe("Strong wind advisory (Chiba)");
  });

  it("treats 発表警報・注意報はなし as nothing in effect", () => {
    expect(parseJmaWarnings("130000", fixture("jma-warning-130000-none.json"))!.warnings).toEqual([]);
  });

  it("counts upgrades as active and sorts warnings before advisories", () => {
    const w = parseJmaWarnings("150000", fixture("jma-warning-150000-snowstorm.json"))!;
    expect(w.warnings.map((x) => [x.code, x.level])).toEqual([["02", 2], ["06", 2], ["13", 1], ["26", 1]]);
    expect(isActiveStatus("特別警報から警報")).toBe(true);
    expect(isActiveStatus("解除")).toBe(false);
    expect(isActiveStatus(undefined)).toBe(false);
  });

  it("returns null for bodies that are not warning files", () => {
    expect(parseJmaWarnings("130000", null)).toBeNull();
    expect(parseJmaWarnings("130000", { foo: 1 })).toBeNull();
    expect(parseJmaWarnings("130000", [])).toBeNull();
    expect(parseJmaWarnings("130000", { areaTypes: [{ areas: [{ warnings: [{ code: 15 }] }] }] })!.warnings).toEqual([]);
  });

  it("client: fetches the office file, caches it, serves stale on failure, and drops unknown offices", async () => {
    const urls: string[] = [];
    let fail = false;
    let now = 0;
    const client = new JmaWarningsClient(async (u) => {
      urls.push(u);
      if (fail) throw new Error("offline");
      return u.endsWith("120000.json") ? json(fixture("jma-warning-120000.json")) : json({ nope: true });
    }, { now: () => now, logger: quiet });
    const a = await client.warnings(["120000", "130000"]);
    expect(urls).toEqual([JMA_WARNING_URL("120000"), JMA_WARNING_URL("130000")]);
    expect(a.get("120000")!.warnings).toHaveLength(1);
    expect(a.has("130000")).toBe(false);
    await client.warnings(["120000"]);
    expect(urls).toHaveLength(2);
    now = 11 * 60_000;
    fail = true;
    const b = await client.warnings(["120000"]);
    expect(urls).toHaveLength(3);
    expect(b.get("120000")!.warnings).toHaveLength(1);
  });

  it("client: a timeout gives unknown, not an error", async () => {
    const client = new JmaWarningsClient((_u, init) => new Promise((_, reject) => init?.signal?.addEventListener("abort", () => reject(new Error("aborted")))), { timeoutMs: 20, logger: quiet });
    expect((await client.warnings(["130000"])).size).toBe(0);
  });
});

describe("P2P地震情報 quakes", () => {
  it("parses JST times and shindo scales", () => {
    expect(p2pTimeToIso("2026/12/18 05:12:00")).toBe("2026-12-17T20:12:00.000Z");
    expect(p2pTimeToIso("2026/12/18 05:16:02.100")).toBe("2026-12-17T20:16:02.100Z");
    expect(p2pTimeToIso("yesterday")).toBeNull();
    expect([40, 45, 46, 50, 55, 60, 70, 30, -1].map(shindoLabel)).toEqual(["4", "5-", "5-", "5+", "6-", "6+", "7", "3", null]);
  });

  it("merges the prompt and detailed reports of one quake and skips junk", () => {
    const q = parseP2PQuakes(fixture("p2pquake-history.json"));
    expect(q).toHaveLength(2);
    expect(q[0]).toMatchObject({ at: "2026-12-17T20:12:00.000Z", epicenter: "千葉県北西部", magnitude: 5.1, maxScale: 45 });
    expect(q[1]!.epicenter).toBe("石川県能登地方");
    expect(parseP2PQuakes({ not: "an array" })).toEqual([]);
  });

  it("flags shindo 4+ on the line's prefectures within 2 h before `at`", () => {
    const q = parseP2PQuakes(fixture("p2pquake-history.json"));
    const now = new Date("2026-12-17T21:00:00Z");
    expect(quakeFlagFor(q, ["東京都", "千葉県"], now, now)).toEqual({ maxShindo: "5-", epicenter: "千葉県北西部", at: "2026-12-17T20:12:00.000Z" });
    expect(quakeFlagFor(q, ["東京都"], now, now)!.maxShindo).toBe("4");
    // Kanagawa only felt 3; Ishikawa's quake was weak and old.
    expect(quakeFlagFor(q, ["神奈川県"], now, now)).toBeNull();
    expect(quakeFlagFor(q, ["石川県"], now, now)).toBeNull();
    // More than 2 h later, and a window starting well in the future, see nothing.
    expect(quakeFlagFor(q, ["千葉県"], new Date("2026-12-17T22:30:00Z"), new Date("2026-12-17T22:30:00Z"))).toBeNull();
    expect(quakeFlagFor(q, ["千葉県"], new Date("2026-12-18T03:00:00Z"), now)).toBeNull();
  });

  it("client: caches 60 s and returns [] when the API is down", async () => {
    let calls = 0;
    let now = 0;
    const ok = new P2PQuakeClient(async (u) => {
      calls++;
      expect(u).toBe(P2P_QUAKE_URL);
      return json(fixture("p2pquake-history.json"));
    }, { now: () => now });
    expect(await ok.recent()).toHaveLength(2);
    await ok.recent();
    expect(calls).toBe(1);
    now = 61_000;
    await ok.recent();
    expect(calls).toBe(2);
    const down = new P2PQuakeClient(async () => json({}, 503), { logger: quiet });
    expect(await down.recent()).toEqual([]);
  });
});

describe("risk weather", () => {
  it("asks Open-Meteo for the JMA model at every risk point; the key switches to the commercial host", () => {
    const u = new URL(riskForecastUrl());
    expect(u.host).toBe("api.open-meteo.com");
    expect(u.searchParams.get("models")).toBe("jma_seamless");
    expect(u.searchParams.get("latitude")!.split(",")).toHaveLength(RISK_POINTS.length);
    const k = new URL(riskForecastUrl(RISK_POINTS, "k123"));
    expect(k.host).toBe("customer-api.open-meteo.com");
    expect(k.searchParams.get("apikey")).toBe("k123");
  });

  it("takes window maxima at the line's points only", () => {
    const h = 3_600_000;
    const t0 = Date.UTC(2026, 11, 18, 12);
    const s = (location: string, i: number, gustKmh: number | null, precip: number | null) => ({ location, time: t0 + i * h, durationH: 1, precipMmH: precip, snowCmH: 0, gustKmh, tempC: 5 });
    const samples = [s("bayKeiyo", 1, 72, 2), s("bayKeiyo", 3, 90, 0), s("chiba", 2, 60, 12), s("tokyo", 2, 200, 99), s("bayKeiyo", 14, 150, 50)];
    const w = windowWeather(samples, riskPointKeys("keiyo"), t0, t0 + 12 * h);
    expect(w).toEqual({ gustMaxMs: 25, rainMaxMmH: 12, snowMaxCmH: 0, gustPeakAt: new Date(t0 + 3 * h).toISOString() });
    expect(windowWeather([], ["tokyo"], t0, t0 + h)).toEqual({ gustMaxMs: null, rainMaxMmH: null, snowMaxCmH: null, gustPeakAt: null });
  });
});
