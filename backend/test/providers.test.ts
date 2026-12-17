import { describe, expect, it } from "vitest";
import { MockProvider } from "../src/providers/mock.js";
import { OdptProvider, parseOdpt, railwayToLine } from "../src/providers/odpt.js";
import { buildProviders } from "../src/services.js";
import { loadConfig } from "../src/config.js";

const at = new Date("2026-12-14T21:50:00Z");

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
    expect(railwayToLine("odpt.Railway:TokyoMetro.Ginza")).toBe("metroGinza");
    expect(railwayToLine("odpt.Railway:Toei.Shinjuku")).toBe("toeiShinjuku");
    expect(railwayToLine("odpt.Railway:Tokyu.Meguro")).toBe("tokyuMeguro");
    expect(railwayToLine("odpt.Railway:JR-East.Tokaido")).toBe("tokaidoLine");
    expect(railwayToLine("odpt.Railway:JR-Central.TokaidoShinkansen")).toBe("tokaido");
    expect(railwayToLine("odpt.Railway:YokohamaMinatomirai.Minatomirai")).toBe("minatomirai");
    expect(railwayToLine("odpt.Railway:Odakyu.Odawara")).toBeNull();
    expect(railwayToLine("odpt.Railway:Toei.Arakawa")).toBeNull();
  });

  it("parses statuses", () => {
    const r = parseOdpt(sample, at);
    expect(r).toHaveLength(3);
    expect(r[0]).toMatchObject({ line: "tohoku", kind: "delayed", delayMinutes: 30, source: "odpt" });
    expect(r[1]).toMatchObject({ line: "joetsu", kind: "normal" });
    expect(r[2]).toMatchObject({ line: "metroGinza", kind: "normal" });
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

// Hand-written in ODPT's TrainInformation shape (this sandbox can't reach odpt.org).
describe("OdptProvider — Tokyo subway and private lines", () => {
  const tokyo = [
    {
      "@type": "odpt:TrainInformation",
      "odpt:operator": "odpt.Operator:TokyoMetro",
      "odpt:railway": "odpt.Railway:TokyoMetro.Marunouchi",
      "odpt:trainInformationText": { ja: "現在、平常どおり運転しています。", en: "Trains are operating normally." },
    },
    {
      "@type": "odpt:TrainInformation",
      "odpt:operator": "odpt.Operator:TokyoMetro",
      "odpt:railway": "odpt.Railway:TokyoMetro.MarunouchiBranch",
      "odpt:trainInformationStatus": { ja: "遅延", en: "Delay" },
      "odpt:trainInformationText": { ja: "中野坂上駅での車両点検の影響で、最大20分の遅れが出ています。" },
    },
    {
      "@type": "odpt:TrainInformation",
      "odpt:operator": "odpt.Operator:Toei",
      "odpt:railway": "odpt.Railway:Toei.Asakusa",
      "odpt:trainInformationText": { ja: "現在、１５分以上の遅延はありません。" },
    },
    {
      "@type": "odpt:TrainInformation",
      "odpt:operator": "odpt.Operator:Toei",
      "odpt:railway": "odpt.Railway:Toei.Oedo",
      "odpt:trainInformationStatus": { ja: "運転見合わせ" },
      "odpt:trainInformationText": { ja: "大門駅での人身事故の影響で、全線で運転を見合わせています。" },
    },
    {
      "@type": "odpt:TrainInformation",
      "odpt:operator": "odpt.Operator:Tokyu",
      "odpt:railway": "odpt.Railway:Tokyu.Toyoko",
      "odpt:trainInformationStatus": { ja: "運転再開" },
      "odpt:trainInformationText": { ja: "運転を再開しましたが、ダイヤが乱れています。" },
    },
    { "odpt:operator": "odpt.Operator:Toei", "odpt:trainInformationText": { ja: "都営バスのお知らせ" } },
  ];

  it("reads normal, delayed (worst of main + branch), Toei's 'no delays' text, suspended, and disrupted schedules", () => {
    const r = Object.fromEntries(parseOdpt(tokyo, at).map((s) => [s.line, s]));
    expect(r.metroMarunouchi).toMatchObject({ kind: "delayed", delayMinutes: 20 });
    expect(r.toeiAsakusa).toMatchObject({ kind: "normal", delayMinutes: null });
    expect(r.toeiOedo).toMatchObject({ kind: "suspended" });
    expect(r.tokyuToyoko).toMatchObject({ kind: "delayed" });
    expect(Object.keys(r)).toHaveLength(4);
  });

  it("public instance needs no key and only reports subway/private lines", async () => {
    let url = "";
    const p = new OdptProvider(null, async (u) => {
      url = u;
      return Response.json([{ "odpt:railway": "odpt.Railway:JR-East.TohokuShinkansen", "odpt:trainInformationText": { en: "Delay" } }, { "odpt:railway": "odpt.Railway:TokyoMetro.Ginza", "odpt:trainInformationText": { en: "Normal" } }, ...tokyo]);
    });
    expect(p.name).toBe("odpt-public");
    const res = await p.fetchStatuses();
    expect(new URL(url).host).toBe("api-public.odpt.org");
    expect(new URL(url).searchParams.has("acl:consumerKey")).toBe(false);
    expect(res.map((s) => s.line).sort()).toEqual(["metroGinza", "metroMarunouchi", "toeiAsakusa", "toeiOedo", "tokyuToyoko"]);
  });
});

describe("buildProviders", () => {
  it("skips ODPT without a key and adds mock when configured", () => {
    expect(buildProviders(loadConfig({})).map((p) => p.name)).toEqual(["jrwest", "jrcentral", "jrkyushu", "jrhokkaido", "jreast", "jreast-kanto", "private-rail", "odpt-public"]);
    const cfg = loadConfig({
      ODPT_CONSUMER_KEY: "k",
      MOCK_STATUS: '{"tohoku":{"kind":"normal"}}',
      DISABLE_PROVIDERS: "jreast,jreast-kanto,jrwest,jrcentral,jrkyushu,jrhokkaido,private-rail",
    });
    expect(buildProviders(cfg).map((p) => p.name)).toEqual(["mock", "odpt", "odpt-public"]);
  });
});
