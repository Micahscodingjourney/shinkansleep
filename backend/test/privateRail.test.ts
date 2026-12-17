import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import {
  KEIKYU_URL,
  MINATOMIRAI_URL,
  parseKeikyu,
  parseMinatomirai,
  parseSotetsu,
  parseTokyu,
  PrivateRailProvider,
  SOTETSU_URL,
  TOKYU_URL,
} from "../src/providers/privateRail.js";

const at = new Date("2026-12-17T21:35:00Z");
const fx = (name: string) => readFileSync(new URL(`./fixtures/private/${name}`, import.meta.url), "utf8");
// Real captures from each operator's site, 2026-12-18 06:35 JST (all normal).
const tokyu = JSON.parse(fx("tokyu-unten2.json")) as Record<string, unknown>;
const sotetsu = JSON.parse(fx("sotetsu-status.json")) as unknown[];
const keikyu = fx("keikyu.html");
const minatomirai = fx("minatomirai.html");

describe("Tōkyū", () => {
  it("reads the real feed: Tōyoko, Meguro, Den-en-toshi normal", () => {
    const s = parseTokyu(tokyu, at);
    expect(s.map((x) => [x.line, x.kind, x.source])).toEqual([
      ["tokyuToyoko", "normal", "tokyu"],
      ["tokyuMeguro", "normal", "tokyu"],
      ["tokyuDenEnToshi", "normal", "tokyu"],
    ]);
    expect(s[0]!.message).toBe("東横線は、平常通り運転しています。");
  });

  it("status 2 is suspended; 1 with a delay text is delayed with minutes", () => {
    const s = parseTokyu(
      {
        ...tokyu,
        check_ty: "1,2",
        unten_ty: "東横線は、人身事故の影響で運転を見合わせています。",
        check_dt: "0,1",
        unten_dt: "田園都市線は、車両点検の影響で上下線に最大20分の遅れが出ています。",
      },
      at,
    );
    expect(s[0]).toMatchObject({ line: "tokyuToyoko", kind: "suspended" });
    expect(s[2]).toMatchObject({ line: "tokyuDenEnToshi", kind: "delayed", delayMinutes: 20 });
  });

  it("status 1/3 never reads as normal even if the text sounds calm", () => {
    const s = parseTokyu({ ...tokyu, check_mg: "0,3", unten_mg: "目黒線は、ダイヤ改正のお知らせがあります。" }, at);
    expect(s[1]!.kind).toBe("notice");
  });

  it("throws on an unrecognizable feed", () => {
    expect(() => parseTokyu({}, at)).toThrow();
    expect(() => parseTokyu("nope", at)).toThrow();
  });
});

describe("Keikyū", () => {
  it("reads the real page as normal", () => {
    expect(parseKeikyu(keikyu, at)).toEqual([
      expect.objectContaining({ line: "keikyuMain", kind: "normal", message: "京急線は平常通り運転しています。", source: "keikyu" }),
    ]);
  });

  it("reads a disruption sentence", () => {
    const html = keikyu.replace("京急線は平常通り運転しています。", "京急線は、踏切内点検の影響で、品川～横浜駅間の上下線で運転を見合わせています。");
    expect(parseKeikyu(html, at)[0]!.kind).toBe("suspended");
    const late = keikyu.replace("京急線は平常通り運転しています。", "京急線は、信号故障の影響で、上下線に約15分の遅れが出ています。");
    expect(parseKeikyu(late, at)[0]).toMatchObject({ kind: "delayed", delayMinutes: 15 });
  });

  it("throws when the status span is gone", () => {
    expect(() => parseKeikyu("<html><body></body></html>", at)).toThrow();
  });
});

describe("Sōtetsu", () => {
  it("reads the real feed as normal", () => {
    expect(parseSotetsu(sotetsu, at)[0]).toMatchObject({ line: "sotetsuMain", kind: "normal", source: "sotetsu" });
  });

  it("IRREGULAR items are disrupted", () => {
    const item = { ...(sotetsu[0] as object), IRREGULAR: true, E_STATUS: "遅延", MSG: "相鉄線は、車両故障の影響で、上下線に30分程度の遅れが出ています。" };
    expect(parseSotetsu([item], at)[0]).toMatchObject({ kind: "delayed", delayMinutes: 30 });
    const vague = { ...(sotetsu[0] as object), IRREGULAR: true, MSG: "相鉄線からのお知らせがあります。" };
    expect(parseSotetsu([vague], at)[0]!.kind).toBe("notice");
  });

  it("throws on an empty feed", () => {
    expect(() => parseSotetsu([], at)).toThrow();
  });
});

describe("Minatomirai", () => {
  it("reads the real page as normal", () => {
    expect(parseMinatomirai(minatomirai, at)[0]).toMatchObject({
      line: "minatomirai",
      kind: "normal",
      message: "みなとみらい線は、平常通り運行しています。",
    });
  });

  it("a non-normal box is never normal", () => {
    const html = minatomirai
      .replace('class="normal"', 'class="trouble"')
      .replace("みなとみらい線は、平常通り運行しています。", "みなとみらい線は、東横線内での人身事故の影響で、遅れが出ています。");
    expect(parseMinatomirai(html, at)[0]!.kind).toBe("delayed");
  });

  it("throws when the status box is gone", () => {
    expect(() => parseMinatomirai("<html><body></body></html>", at)).toThrow();
  });
});

describe("PrivateRailProvider", () => {
  const ok = async (url: string) => {
    if (url === TOKYU_URL) return new Response(JSON.stringify(tokyu));
    if (url === SOTETSU_URL) return new Response(JSON.stringify(sotetsu));
    if (url === KEIKYU_URL) return new Response(keikyu);
    if (url === MINATOMIRAI_URL) return new Response(minatomirai);
    return new Response("?", { status: 404 });
  };
  const quiet = { warn: () => {} };

  it("returns all six lines", async () => {
    const s = await new PrivateRailProvider(ok, () => at, quiet).fetchStatuses();
    expect(s.map((x) => x.line).sort()).toEqual(["keikyuMain", "minatomirai", "sotetsuMain", "tokyuDenEnToshi", "tokyuMeguro", "tokyuToyoko"]);
    expect(s.every((x) => x.kind === "normal")).toBe(true);
  });

  it("one operator failing only makes its own lines unknown", async () => {
    const f = async (url: string) => (url === KEIKYU_URL ? new Response("down", { status: 503 }) : ok(url));
    const s = Object.fromEntries((await new PrivateRailProvider(f, () => at, quiet).fetchStatuses()).map((x) => [x.line, x]));
    expect(s.keikyuMain!.kind).toBe("unknown");
    expect(s.tokyuToyoko!.kind).toBe("normal");
  });

  it("throws when every operator fails, so the aggregator can reuse its last good answer", async () => {
    const p = new PrivateRailProvider(async () => new Response("down", { status: 503 }), () => at, quiet);
    await expect(p.fetchStatuses()).rejects.toThrow();
  });
});
