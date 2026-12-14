import { describe, expect, it } from "vitest";
import { MockProvider } from "../src/providers/mock.js";
import { OdptProvider, parseOdpt, railwayToLine } from "../src/providers/odpt.js";
import { UnsupportedProvider } from "../src/providers/unsupported.js";
import { buildProviders } from "../src/services.js";
import { loadConfig } from "../src/config.js";

const at = new Date("2026-12-14T21:50:00Z");

describe("UnsupportedProvider", () => {
  it("returns unknown for tokaido/sanyo/kyushu/nishiKyushu with an explanation", async () => {
    const res = await new UnsupportedProvider(undefined, () => at).fetchStatuses();
    expect(res.map((r) => r.line)).toEqual(["tokaido", "sanyo", "kyushu", "nishiKyushu"]);
    for (const r of res) {
      expect(r.kind).toBe("unknown");
      expect(r.message).toMatch(/No public live status feed/);
    }
    expect(res[0]!.message).toMatch(/JR Central/);
  });
});

describe("MockProvider", () => {
  it("accepts object form", async () => {
    const p = new MockProvider(JSON.stringify({ tohoku: { kind: "delayed", delayMinutes: 25, message: "Snow" } }), () => at);
    expect(await p.fetchStatuses()).toEqual([
      { line: "tohoku", kind: "delayed", delayMinutes: 25, message: "Snow", source: "mock", fetchedAt: at.toISOString() },
    ]);
  });
  it("accepts array form", async () => {
    const p = new MockProvider(JSON.stringify([{ line: "tokaido", kind: "suspended" }]));
    expect((await p.fetchStatuses())[0]).toMatchObject({ line: "tokaido", kind: "suspended", delayMinutes: null });
  });
  it("rejects bad input", () => {
    expect(() => new MockProvider(`{"tohoku":{"kind":"late"}}`)).toThrow();
    expect(() => new MockProvider(`{"atlantis":{"kind":"normal"}}`)).toThrow();
  });
});

describe("OdptProvider", () => {
  const sample = [
    {
      "odpt:railway": "odpt.Railway:JR-East.TohokuShinkansen",
      "odpt:trainInformationStatus": { ja: "遅延", en: "Delay" },
      "odpt:trainInformationText": { ja: "最大30分の遅れ", en: "Trains are delayed by up to 30 minutes." },
    },
    { "odpt:railway": "odpt.Railway:JR-East.JoetsuShinkansen", "odpt:trainInformationText": { ja: "平常どおり運転しています。" } },
    { "odpt:railway": "odpt.Railway:TokyoMetro.Ginza", "odpt:trainInformationText": { en: "Normal" } },
  ];

  it("maps railways to lines", () => {
    expect(railwayToLine("odpt.Railway:JR-Kyushu.NishiKyushuShinkansen")).toBe("nishiKyushu");
    expect(railwayToLine("odpt.Railway:JR-Kyushu.KyushuShinkansen")).toBe("kyushu");
    expect(railwayToLine("odpt.Railway:TokyoMetro.Ginza")).toBeNull();
  });

  it("parses statuses", () => {
    const r = parseOdpt(sample, at);
    expect(r).toHaveLength(2);
    expect(r[0]).toMatchObject({ line: "tohoku", kind: "delayed", delayMinutes: 30, source: "odpt" });
    expect(r[1]).toMatchObject({ line: "joetsu", kind: "normal" });
  });

  it("puts the consumer key in the query", async () => {
    let url = "";
    const p = new OdptProvider("SECRET", async (u) => {
      url = u;
      return Response.json(sample);
    });
    await p.fetchStatuses();
    expect(new URL(url).searchParams.get("acl:consumerKey")).toBe("SECRET");
  });
});

describe("buildProviders", () => {
  it("skips ODPT without a key and adds mock when configured", () => {
    expect(buildProviders(loadConfig({})).map((p) => p.name)).toEqual(["jreast", "unsupported"]);
    const cfg = loadConfig({ ODPT_CONSUMER_KEY: "k", MOCK_STATUS: '{"tohoku":{"kind":"normal"}}', DISABLE_PROVIDERS: "jreast" });
    expect(buildProviders(cfg).map((p) => p.name)).toEqual(["mock", "odpt", "unsupported"]);
  });
});
