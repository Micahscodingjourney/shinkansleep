import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import { JrCentralProvider, parseJrCentral } from "../src/providers/jrcentral.js";
import { JrHokkaidoProvider, parseJrHokkaido } from "../src/providers/jrhokkaido.js";
import { JrKyushuProvider, parseJrKyushu } from "../src/providers/jrkyushu.js";
import { JrWestProvider, kindOfCondition, parseJrWest } from "../src/providers/jrwest.js";
import { USER_AGENT } from "../src/providers/types.js";

// Fixtures are the real JSON the official pages loaded on 2026-12-15 ~10:18 JST
// (JR West trimmed to its two Shinkansen areas; nothing else edited).
const at = new Date("2026-12-15T01:18:00Z");
const fixture = (p: string) => JSON.parse(readFileSync(new URL(`./fixtures/${p}`, import.meta.url), "utf8").replace(/^﻿/, ""));
const clone = <T>(x: T): T => structuredClone(x);
const byLine = <T extends { line: string }>(xs: T[]) => Object.fromEntries(xs.map((s) => [s.line, s]));

const central = {
  serviceStatus: fixture("jrcentral/service_status.json"),
  trainLocation: fixture("jrcentral/train_location_info.json"),
  suspension: fixture("jrcentral/suspension_info.json"),
  pageMessage: fixture("jrcentral/ti01_ja.json"),
};

describe("JR Central (real fixture)", () => {
  const s = byLine(parseJrCentral(central, at));

  it("Tōkaidō is normal: no announcements, trains a few minutes late at most", () => {
    expect(s.tokaido).toMatchObject({ kind: "normal", delayMinutes: null, source: "jrcentral", fetchedAt: at.toISOString() });
    expect(s.tokaido!.message).toMatch(/trains running; typical delay 0 min/);
  });

  it("Sanyō is normal from the train positions", () => {
    expect(s.sanyo).toMatchObject({ kind: "normal", source: "jrcentral" });
  });

  it("Kyūshū gets a notice for through trains cut short south of Kumamoto (earthquake)", () => {
    expect(s.kyushu).toMatchObject({ kind: "notice", delayMinutes: null });
    expect(s.kyushu!.message).toMatch(/3 through trains.*Kumamoto–Kagoshima-Chuo/);
  });

  it("marks a line delayed when the typical train is 5+ min late", () => {
    const d = clone(central);
    for (const part of ["atStation", "betweenStation"] as const) {
      for (const st of d.trainLocation.trainLocationInfo[part].bounds["1"]) for (const t of st.trains) t.delay = 25;
      for (const st of d.trainLocation.trainLocationInfo[part].bounds["2"]) for (const t of st.trains) t.delay = 15;
    }
    const r = byLine(parseJrCentral(d, at));
    expect(r.tokaido!.kind).toBe("delayed");
    expect([15, 20, 25]).toContain(r.tokaido!.delayMinutes);
  });

  it("an announced suspension wins", () => {
    const d = clone(central);
    d.serviceStatus.serviceStatusInfo.serviceStatusIsEnabled = true;
    d.serviceStatus.serviceStatusInfo.data = [{ status: 2, station: { start: "7", end: "10" }, direction: "1" }];
    const r = byLine(parseJrCentral(d, at));
    expect(r.tokaido).toMatchObject({ kind: "suspended", delayMinutes: null });
    expect(r.tokaido!.message).toMatch(/Service suspended between Shizuoka and Nagoya/);
    expect(r.sanyo!.kind).toBe("normal");
  });

  it("throws on an unexpected shape (aggregator then fails safe)", () => {
    expect(() => parseJrCentral({ ...central, trainLocation: { nope: 1 } }, at)).toThrow();
  });

  it("fetches the four JSON files with our User-Agent", async () => {
    const urls: string[] = [];
    const files: Record<string, unknown> = {
      service_status: central.serviceStatus, train_location_info: central.trainLocation,
      suspension_info: central.suspension, ti01_ja: central.pageMessage,
    };
    const fake = async (url: string, init?: RequestInit) => {
      urls.push(url);
      expect((init?.headers as Record<string, string>)["User-Agent"]).toBe(USER_AGENT);
      const key = url.split("/").pop()!.replace(".json", "");
      return new Response("﻿" + JSON.stringify(files[key]), { status: 200 });
    };
    const res = await new JrCentralProvider(fake, "https://x/", () => at).fetchStatuses();
    expect(urls.sort()).toEqual(["https://x/service_status.json", "https://x/suspension_info.json", "https://x/ti01_ja.json", "https://x/train_location_info.json"]);
    expect(res.map((r) => r.line)).toEqual(["tokaido", "sanyo", "kyushu"]);
  });

  it("HTTP errors throw", async () => {
    const p = new JrCentralProvider(async () => new Response("no", { status: 503 }), "https://x/", () => at);
    await expect(p.fetchStatuses()).rejects.toThrow(/503/);
  });
});

describe("JR West (real fixture)", () => {
  const raw = fixture("jrwest/trafficinfo.json");
  const s = byLine(parseJrWest(raw, at));

  it("Hokuriku: connection-wait delays Tsuruga–Toyama, up to 40 min", () => {
    expect(s.hokuriku).toMatchObject({ kind: "delayed", delayMinutes: 40, source: "jrwest" });
    expect(s.hokuriku!.message).toMatch(/接続待ち合わせ.*敦賀〜富山/);
  });

  it("Sanyō: earthquake destination-change notice only", () => {
    expect(s.sanyo).toMatchObject({ kind: "notice", delayMinutes: null });
    expect(s.sanyo!.message).toMatch(/熊本地震/);
  });

  it("a day with no incidents is normal", () => {
    const d = clone(raw);
    for (const a of d.areaTrafficInfos) for (const day of a.dailyData) day.date = "2000-01-01";
    expect(parseJrWest(d, at).map((x) => x.kind)).toEqual(["normal", "normal"]);
  });

  it("maps condition labels", () => {
    expect(kindOfCondition("運転見合わせ")).toBe("suspended");
    expect(kindOfCondition("一部列車遅延")).toBe("delayed");
    expect(kindOfCondition("一部列車運休")).toBe("notice");
    expect(kindOfCondition("お知らせ")).toBe("notice");
  });

  it("provider throws on a bad document", async () => {
    const p = new JrWestProvider(async () => new Response("{}", { status: 200 }), "https://x", () => at);
    await expect(p.fetchStatuses()).rejects.toThrow();
  });
});

describe("JR Hokkaido (real fixture)", () => {
  const raw = fixture("jrhokkaido/senku_24_en.json");

  it("flag 0 is normal", () => {
    expect(parseJrHokkaido(raw, at)).toEqual([
      expect.objectContaining({ line: "hokkaido", kind: "normal", delayMinutes: null, source: "jrhokkaido" }),
    ]);
  });

  it("flag 1 with delayed trains is delayed with the longest delay", () => {
    const d = clone(raw);
    d.today.areaStatus.shin = 1;
    d.today.gaikyo = [{ title: "", honbun: "Some trains are delayed due to snow." }];
    d.today.chienTrains = [{ name: "Hayabusa 1", jokyo: "Delayed about 40 min" }, { name: "Hayabusa 3", jokyo: "30 min late" }];
    expect(parseJrHokkaido(d, at)[0]).toMatchObject({ kind: "delayed", delayMinutes: 40 });
  });

  it("flag 1 with a suspension is suspended", () => {
    const d = clone(raw);
    d.today.areaStatus.shin = 1;
    d.today.gaikyo = [{ title: "", honbun: "Operations are suspended between Shin-Aomori and Shin-Hakodate-Hokuto." }];
    expect(parseJrHokkaido(d, at)[0]).toMatchObject({ kind: "suspended", delayMinutes: null });
  });

  it("provider strips the BOM", async () => {
    const body = "﻿" + JSON.stringify(raw);
    const p = new JrHokkaidoProvider(async () => new Response(body, { status: 200 }), "https://x", () => at);
    expect((await p.fetchStatuses())[0]!.kind).toBe("normal");
  });
});

describe("JR Kyushu (real fixture)", () => {
  const xml = readFileSync(new URL("./fixtures/jrkyushu/IDS2Web.xml", import.meta.url), "utf8");
  const withShin = (inner: string) =>
    xml.replace(/<nm>Kyushu-Shinkansen<\/nm>\s*<sts>0<\/sts>/, `<nm>Kyushu-Shinkansen</nm><sts>1</sts>${inner}`);

  it("both Kyushu lines normal when sts is 0", () => {
    const s = byLine(parseJrKyushu({ xml }, at));
    expect(s.kyushu).toMatchObject({ kind: "normal", source: "jrkyushu", delayMinutes: null });
    expect(s.nishiKyushu).toMatchObject({ kind: "normal", source: "jrkyushu" });
  });

  it("sts 1 with a delay notice is delayed with minutes", () => {
    const s = byLine(parseJrKyushu({ xml: withShin("<eif><time>202612151000</time><txt>大雨の影響で、一部列車に最大40分の遅れが発生しています。</txt></eif>") }, at));
    expect(s.kyushu).toMatchObject({ kind: "delayed", delayMinutes: 40 });
    expect(s.nishiKyushu!.kind).toBe("normal");
  });

  it("sts 1 with a suspension notice is suspended", () => {
    const s = byLine(parseJrKyushu({ xml: withShin("<eif><time>1</time><txt>地震の影響で、熊本～鹿児島中央駅間の運転を見合わせています。</txt></eif>") }, at));
    expect(s.kyushu!.kind).toBe("suspended");
  });

  it("the long-term suspension flag file marks the line suspended", () => {
    const s = byLine(parseJrKyushu({ xml, longTerm: { nishiKyushu: "1" } }, at));
    expect(s.nishiKyushu!.kind).toBe("suspended");
    expect(s.kyushu!.kind).toBe("normal");
  });

  it("throws when no Shinkansen area is present", () => {
    expect(() => parseJrKyushu({ xml: "<IDS2Web><info/></IDS2Web>" }, at)).toThrow();
  });

  it("provider fetches the XML and both flag files", async () => {
    const urls: string[] = [];
    const fake = async (url: string) => {
      urls.push(url);
      return new Response(url.endsWith(".xml") ? xml : "0", { status: 200 });
    };
    const res = await new JrKyushuProvider(fake, "https://x/", () => at).fetchStatuses();
    expect(urls.sort()).toEqual(["https://x/IDS2Web.xml", "https://x/nishi.txt", "https://x/shin.txt"]);
    expect(res.map((r) => r.line)).toEqual(["kyushu", "nishiKyushu"]);
  });
});
