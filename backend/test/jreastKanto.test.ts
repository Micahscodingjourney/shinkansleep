import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import {
  certificateBand,
  JrEastKantoProvider,
  normalizeName,
  parseDelayCertificate,
  parseJrEastKantoHtml,
} from "../src/providers/jreastKanto.js";
import { JR_EAST_KANTO_LINES } from "../src/types.js";

const at = new Date("2026-12-16T05:20:00Z");
const fixture = readFileSync(new URL("./fixtures/jreast-kanto.html", import.meta.url), "utf8");
const tokaidoPage = readFileSync(new URL("./fixtures/jreast-line-tokaido.html", import.meta.url), "utf8");
const byLine = (html: string) => Object.fromEntries(parseJrEastKantoHtml(html, at).map((s) => [s.line, s]));

const row = (name: string, cls: string, text: string) =>
  `<div class="rosenBox"><p class="rosen_name"><span class="rosen_ico"><img alt="J"></span>${name}</p>` +
  `<div class="rosen_infoBox"><p class="${cls}">${text}</p></div></div>`;

// Real page saved from traininfo.jreast.co.jp/train_info/e/kanto.aspx on 2026-12-16 14:20 JST:
// Tōkaidō and Keihin-Tōhoku delayed (noise on the Shōnan-Shinjuku Line), everything else in Tokyo normal.
describe("parseJrEastKantoHtml — real page", () => {
  const s = byLine(fixture);

  it("returns every Kanto line, all from jreast, none unknown", () => {
    expect(Object.keys(s).sort()).toEqual([...JR_EAST_KANTO_LINES].sort());
    for (const v of Object.values(s)) {
      expect(v.source).toBe("jreast");
      expect(v.kind).not.toBe("unknown");
    }
  });

  it("reads today's delays on the commuter Tōkaidō Line and Keihin-Tōhoku", () => {
    expect(s.tokaidoLine).toMatchObject({ kind: "delayed" });
    expect(s.tokaidoLine!.message).toMatch(/Tōkaidō Line Outbound line has delayed operation/);
    expect(s.keihinTohoku).toMatchObject({ kind: "delayed" });
  });

  it("everything else in central Tokyo is normal", () => {
    for (const l of ["yamanote", "saikyo", "shonanShinjuku", "uenoTokyo", "yokosuka", "chuoRapid", "chuoSobuLocal", "sobuRapid", "keiyo", "musashino", "nambu", "yokohamaLine", "jobanRapid", "jobanLocal", "utsunomiya", "takasaki", "tokyoMonorail"]) {
      expect(s[l], l).toMatchObject({ kind: "normal", delayMinutes: null, message: "Normal operation" });
    }
  });

  it("never reports a Shinkansen line", () => {
    expect(s.tokaido).toBeUndefined();
    expect(s.joetsu).toBeUndefined();
  });
});

describe("parseJrEastKantoHtml — rules", () => {
  it("maps names with and without macrons; skips long-distance Chūō/Sōbu/Jōban rows", () => {
    const html = row("Chuo Line(Rapid Service)", "status delay", "Delay of up to 20 minutes") + row("Chūō Line", "status adjust", "Operation suspended");
    const s = byLine(html);
    expect(s.chuoRapid).toMatchObject({ kind: "delayed", delayMinutes: 20 });
    expect(s.chuoSobuLocal!.kind).toBe("unknown");
  });

  it("combines duplicate rows: most severe wins, notice text kept", () => {
    const html =
      row("Keihin-Tōhoku Line", "status normal", "Normal operation") +
      row("Keihin-Tōhoku Line", "status adjust", "Operation suspended between Yokohama and Ofuna.") +
      row("Keihin-Tōhoku Line", "status info", "Timetable change on Sunday.");
    const s = byLine(html);
    expect(s.keihinTohoku!.kind).toBe("suspended");
    expect(s.keihinTohoku!.message).toBe("Operation suspended between Yokohama and Ofuna. / Timetable change on Sunday.");
  });

  it("lines missing from the page are unknown (fail safe)", () => {
    const s = byLine(row("Yamanote Line", "status normal", "Normal operation"));
    expect(s.yamanote!.kind).toBe("normal");
    expect(s.saikyo).toMatchObject({ kind: "unknown", source: "jreast" });
  });

  it("throws when nothing is recognized", () => {
    expect(() => parseJrEastKantoHtml("<html><body>Maintenance</body></html>", at)).toThrow(/no lines recognized/);
  });

  it("normalizeName strips macrons and punctuation", () => {
    expect(normalizeName("Chūō,Sōbu Line(Local)")).toBe("chuosobulinelocal");
  });
});

describe("JrEastKantoProvider", () => {
  it("fetches the English Kanto page with the app's user agent", async () => {
    let seen: { url: string; ua?: string } | null = null;
    const p = new JrEastKantoProvider(
      async (url, init) => {
        seen ??= { url, ua: (init?.headers as Record<string, string>)["User-Agent"] };
        return new Response(fixture, { status: 200 });
      },
      undefined,
      () => at,
    );
    const res = await p.fetchStatuses();
    expect(seen!.url).toBe("https://traininfo.jreast.co.jp/train_info/e/kanto.aspx");
    expect(seen!.ua).toMatch(/Shinkansleep/);
    expect(res).toHaveLength(JR_EAST_KANTO_LINES.length);
  });

  it("throws on HTTP errors so the aggregator can fail safe", async () => {
    const p = new JrEastKantoProvider(async () => new Response("denied", { status: 403 }));
    await expect(p.fetchStatuses()).rejects.toThrow(/403/);
  });
});

// Trimmed real line page captured with the overview above: today's certificate row is
// "-" (first train–7), 20分 (7–10), 30分 (10–16), 準備中, 準備中.
describe("delay certificate", () => {
  const jst = (hhmm: string) => new Date(`2026-12-16T${hhmm}:00+09:00`);

  it("maps Japan time to the certificate's time band", () => {
    expect(certificateBand(jst("05:30"))).toBe(0);
    expect(certificateBand(jst("07:00"))).toBe(1);
    expect(certificateBand(jst("14:20"))).toBe(2);
    expect(certificateBand(jst("18:00"))).toBe(3);
    expect(certificateBand(jst("23:10"))).toBe(4);
    expect(certificateBand(jst("01:00"))).toBe(4);
  });

  it("reads the current band's minutes", () => {
    expect(parseDelayCertificate(tokaidoPage, jst("14:20"))).toBe(30);
    expect(parseDelayCertificate(tokaidoPage, jst("08:00"))).toBe(20);
  });

  it("returns null for no certificate, not issued yet, or no table", () => {
    expect(parseDelayCertificate(tokaidoPage, jst("06:00"))).toBeNull(); // "-"
    expect(parseDelayCertificate(tokaidoPage, jst("17:00"))).toBeNull(); // 準備中
    expect(parseDelayCertificate("<html><body>maintenance</body></html>", jst("08:00"))).toBeNull();
  });

  it("reads 61分以上 as 61", () => {
    const html = tokaidoPage.replace(/30分/, "61分以上");
    expect(parseDelayCertificate(html, jst("14:20"))).toBe(61);
  });

  it("provider fills minutes for delayed lines from their line pages only", async () => {
    const urls: string[] = [];
    const p = new JrEastKantoProvider(
      async (url) => {
        urls.push(url);
        return new Response(url.includes("line.aspx") ? tokaidoPage : fixture, { status: 200 });
      },
      undefined,
      () => at,
    );
    const s = Object.fromEntries((await p.fetchStatuses()).map((x) => [x.line, x]));
    expect(s.tokaidoLine).toMatchObject({ kind: "delayed", delayMinutes: 30 });
    expect(s.tokaidoLine!.message).toMatch(/delay certificate/);
    expect(s.yamanote).toMatchObject({ kind: "normal", delayMinutes: null });
    const pages = urls.filter((u) => u.includes("line.aspx")).sort();
    expect(pages).toEqual([
      "https://traininfo.jreast.co.jp/train_info/line.aspx?gid=1&lineid=keihin-tohokuline",
      "https://traininfo.jreast.co.jp/train_info/line.aspx?gid=1&lineid=tokaidoline",
    ]);
  });

  it("a failing line page leaves minutes unknown but keeps the status", async () => {
    const p = new JrEastKantoProvider(
      async (url) => (url.includes("line.aspx") ? new Response("no", { status: 500 }) : new Response(fixture, { status: 200 })),
      undefined,
      () => at,
    );
    const s = Object.fromEntries((await p.fetchStatuses()).map((x) => [x.line, x]));
    expect(s.tokaidoLine).toMatchObject({ kind: "delayed", delayMinutes: null });
  });
});
