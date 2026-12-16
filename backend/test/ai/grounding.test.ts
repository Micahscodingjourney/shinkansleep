import { existsSync, readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { describe, expect, it } from "vitest";
import { checkGrounding, extractNumbers, parseKanjiNumber, rawNumbers, type Fact } from "../../src/ai/grounding.js";

const here = dirname(fileURLToPath(import.meta.url));
interface Vector {
  id: string;
  lang: "en" | "ja";
  text: string;
  facts: Fact[];
  expected: { ok: boolean; unsupportedNumbers: string[]; unsupportedEntities: string[]; forbiddenClaims: string[] };
}
const file = JSON.parse(readFileSync(join(here, "../fixtures/grounding-vectors.json"), "utf8")) as { vectors: Vector[] };

describe("grounding vectors (shared with the Swift checker)", () => {
  it("has at least 80 vectors, half Japanese", () => {
    expect(file.vectors.length).toBeGreaterThanOrEqual(80);
    expect(file.vectors.filter((v) => v.lang === "ja").length).toBeGreaterThanOrEqual(40);
    expect(new Set(file.vectors.map((v) => v.id)).size).toBe(file.vectors.length);
  });

  for (const v of file.vectors) {
    it(`${v.id}: ${v.text}`, () => {
      const r = checkGrounding(v.text, v.facts);
      expect(r.ok).toBe(v.expected.ok);
      expect([...r.unsupportedNumbers].sort()).toEqual([...v.expected.unsupportedNumbers].sort());
      expect([...r.unsupportedEntities].sort()).toEqual([...v.expected.unsupportedEntities].sort());
      expect([...r.forbiddenClaims].sort()).toEqual([...v.expected.forbiddenClaims].sort());
    });
  }

  it("matches the vector count the Swift tests declare (when the iOS tree is present)", () => {
    const swift = join(here, "../../../ios/ShinkansleepTests/IntelligenceGroundingTests.swift");
    if (!existsSync(swift)) return;
    const m = /grounding-vectors:\s*(\d+)/.exec(readFileSync(swift, "utf8"));
    if (m) expect(Number(m[1])).toBe(file.vectors.length);
  });
});

describe("number extraction", () => {
  it("parses kanji numerals", () => {
    expect(parseKanjiNumber("二十五")).toBe(25);
    expect(parseKanjiNumber("千二百")).toBe(1200);
    expect(parseKanjiNumber("十")).toBe(10);
  });
  it("ignores idioms and reads half/quarter", () => {
    expect(extractNumbers("一部の列車に遅れ").map((m) => m.value)).toEqual([]);
    expect(extractNumbers("about half an hour").map((m) => m.value)).toEqual([30]);
    expect(extractNumbers("７時半").map((m) => m.value).sort()).toEqual([30, 7]);
  });
  it("rawNumbers ignores slots", () => {
    expect(rawNumbers("Delays of {delay} min after {similarCount} incidents")).toEqual([]);
    expect(rawNumbers("Delays of 25 min")).toEqual(["25"]);
  });
  it("alarm talk is forbidden only when asked", () => {
    expect(checkGrounding("Set an alarm.", []).ok).toBe(true);
    expect(checkGrounding("Set an alarm.", [], { forbidAlarmTalk: true }).forbiddenClaims).toEqual(["alarm"]);
  });
});
