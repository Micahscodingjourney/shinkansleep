import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import { createApp } from "../src/app.js";
import { InMemoryDeviceStore } from "../src/store/devices.js";
import { LINES } from "../src/types.js";
import { LINE_NAMES, SEQUENCES, STATIONS } from "../src/visitor/catalog.js";
import { OPERATORS, operatorsOf } from "../src/visitor/operators.js";
import { buildPack, CATALOG_VERSION, lineKind, packETag, parseLines } from "../src/visitor/pack.js";
import { parseSwiftCatalog } from "../src/visitor/swiftCatalog.js";
import { status } from "./helpers.js";

const core = new URL("../../ios/Shinkansleep/Core/", import.meta.url);
const swift = (name: string) => readFileSync(new URL(name, core), "utf8");
const NOW = new Date("2026-12-18T00:00:00Z");

function app() {
  return createApp({
    aggregator: { getAll: async () => ({ generatedAt: "", lines: [] }), get: async () => status("tokaido", "normal") },
    store: new InMemoryDeviceStore(),
    now: () => NOW,
  });
}

describe("visitor catalog", () => {
  it("matches the iOS StationCatalog and line names (run src/visitor/genCatalog.ts after changing them)", () => {
    const parsed = parseSwiftCatalog(swift("StationCatalog.swift"), swift("Models.swift"));
    expect(Object.keys(STATIONS)).toEqual(parsed.stations.map((s) => s.id));
    for (const s of parsed.stations) expect(STATIONS[s.id], s.id).toEqual([s.en, s.ja]);
    expect(SEQUENCES).toEqual(parsed.sequences);
    for (const [line, en] of Object.entries(parsed.englishNames)) expect(LINE_NAMES[line], line).toEqual([en, parsed.japaneseNames[line]]);
  });

  it("covers every line, and every station of a line is in the catalog", () => {
    for (const line of LINES) {
      expect(SEQUENCES[line]?.length, line).toBeGreaterThan(1);
      expect(LINE_NAMES[line], line).toBeTruthy();
      for (const id of SEQUENCES[line]!) expect(STATIONS[id], `${line}/${id}`).toBeTruthy();
    }
    expect(Object.keys(STATIONS).length).toBeGreaterThan(400);
  });

  it("includes through-running stops first (Komachi boards at Tokyo)", () => {
    expect(SEQUENCES.akita!.slice(0, 5)).toEqual(["tokyo", "ueno", "omiya", "sendai", "morioka"]);
    expect(SEQUENCES.tokaido![0]).toBe("tokyo");
    expect(SEQUENCES.tokaido).toContain("kyoto");
  });

  it("uses the same certificate pages as the app", () => {
    const certificates = swift("DelayCertificates.swift");
    for (const op of Object.values(OPERATORS)) {
      expect(certificates.includes(`"${op.url}"`), op.url).toBe(true);
      if (op.urlEn) expect(certificates.includes(`"${op.urlEn}"`), op.urlEn).toBe(true);
      expect(op.url.startsWith("https://")).toBe(true);
    }
    expect(operatorsOf("tokaido")).toEqual(["jrCentral"]);
    expect(operatorsOf("hokuriku")).toEqual(["jrEast", "jrWest"]);
    expect(operatorsOf("tokyoMonorail")).toEqual(["tokyoMonorail"]);
    expect(operatorsOf("metroGinza")).toEqual(["tokyoMetro"]);
    expect(operatorsOf("yamanote")).toEqual(["jrEast"]);
  });
});

describe("buildPack / parseLines", () => {
  it("builds a compact pack for the lines asked, in LINES order, with only their stations and operators", () => {
    const pack = buildPack(["yamanote", "tokaido", "yamanote"], NOW);
    expect(pack.version).toBe(1);
    expect(pack.catalogVersion).toBe(CATALOG_VERSION);
    expect(pack.generatedAt).toBe("2026-12-18T00:00:00.000Z");
    expect(pack.lines.map((l) => l.id)).toEqual(["tokaido", "yamanote"]);
    const tokaido = pack.lines[0]!;
    expect(tokaido).toMatchObject({ name: "Tōkaidō", nameJa: "東海道", kind: "shinkansen", operators: ["jrCentral"] });
    expect(pack.stations.kyoto).toEqual(["Kyōto", "京都"]);
    expect(pack.stations.shibuya).toEqual(["Shibuya", "渋谷"]);
    expect(pack.stations.sendai).toBeUndefined();
    expect(Object.keys(pack.operators).sort()).toEqual(["jrCentral", "jrEast"]);
    // Every station referenced by a line is named.
    for (const l of pack.lines) for (const s of l.stations) expect(pack.stations[s]).toBeTruthy();
  });

  it("returns all 49 lines when none are asked, and stays small", () => {
    const pack = buildPack([], NOW);
    expect(pack.lines).toHaveLength(49);
    expect(JSON.stringify(pack).length).toBeLessThan(40_000);
  });

  it("labels line kinds", () => {
    expect(lineKind("tohoku")).toBe("shinkansen");
    expect(lineKind("tokyoMonorail")).toBe("jr");
    expect(lineKind("toeiOedo")).toBe("subway");
    expect(lineKind("keikyuMain")).toBe("private");
  });

  it("parses lines", () => {
    expect(parseLines(undefined)).toEqual({ ok: true, lines: [] });
    expect(parseLines("")).toEqual({ ok: true, lines: [] });
    expect(parseLines(" tokaido, ,yamanote,tokaido")).toEqual({ ok: true, lines: ["tokaido", "yamanote"] });
    expect(parseLines("tokaido,narita")).toEqual({ ok: false, line: "narita" });
  });

  it("keeps the ETag stable across time and different for other lines", () => {
    const a = packETag(buildPack(["tokaido"], NOW));
    expect(packETag(buildPack(["tokaido"], new Date("2027-01-01T00:00:00Z")))).toBe(a);
    expect(packETag(buildPack(["tohoku"], NOW))).not.toBe(a);
  });
});

describe("GET /v1/visitor/pack", () => {
  it("serves the pack with caching headers", async () => {
    const res = await app().request("/v1/visitor/pack?lines=tokaido,tokyoMonorail");
    expect(res.status).toBe(200);
    expect(res.headers.get("cache-control")).toBe("public, max-age=86400");
    const etag = res.headers.get("etag");
    expect(etag).toMatch(/^"[0-9a-f]{12}-[0-9a-f]{8}"$/);
    const body = (await res.json()) as { lines: { id: string; stations: string[] }[]; stations: Record<string, unknown> };
    expect(body.lines.map((l) => l.id)).toEqual(["tokaido", "tokyoMonorail"]);
    expect(body.lines[1]!.stations).toContain("haneda-airport-t3");
    expect(body.stations["haneda-airport-t3"]).toBeTruthy();

    const again = await app().request("/v1/visitor/pack?lines=tokaido,tokyoMonorail", { headers: { "If-None-Match": etag! } });
    expect(again.status).toBe(304);
  });

  it("serves every line when lines is missing", async () => {
    const res = await app().request("/v1/visitor/pack");
    expect(res.status).toBe(200);
    expect(((await res.json()) as { lines: unknown[] }).lines).toHaveLength(49);
  });

  it("rejects unknown lines", async () => {
    const res = await app().request("/v1/visitor/pack?lines=tokaido,hogwartsExpress");
    expect(res.status).toBe(400);
    expect(await res.json()).toEqual({ error: "unknown_line", line: "hogwartsExpress" });
  });
});
