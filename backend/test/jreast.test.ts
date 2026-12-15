import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import { JrEastProvider, parseJrEastHtml } from "../src/providers/jreast.js";

const at = new Date("2026-12-14T21:50:00Z");
const fixture = readFileSync(new URL("./fixtures/jreast-shinkansen.html", import.meta.url), "utf8");
const byLine = (html: string) => Object.fromEntries(parseJrEastHtml(html, at).map((s) => [s.line, s]));

// Real page saved from traininfo.jreast.co.jp on 2026-12-15 10:17 JST (all lines normal).
describe("parseJrEastHtml — real page", () => {
  const s = byLine(fixture);

  it("returns all JR East lines incl. hokkaido, all sourced from jreast", () => {
    expect(Object.keys(s).sort()).toEqual(["akita", "hokkaido", "hokuriku", "joetsu", "tohoku", "yamagata"]);
    for (const v of Object.values(s)) {
      expect(v.source).toBe("jreast");
      expect(v.fetchedAt).toBe(at.toISOString());
    }
  });

  it("every line is normal, with a clean message", () => {
    for (const line of ["tohoku", "yamagata", "akita", "joetsu", "hokuriku"]) {
      expect(s[line]).toMatchObject({ kind: "normal", delayMinutes: null, message: "Normal operation" });
    }
  });

  it("regression: the intro paragraph naming 'Akita Shinkansen' is not read as Akita's status", () => {
    expect(s.akita!.message).not.toMatch(/30 minutes|Delay certificate/);
  });

  it("hokkaido shares tohoku status (the footer link to JR Hokkaido is ignored)", () => {
    expect(s.hokkaido!.kind).toBe("normal");
    expect(s.hokkaido!.message).toMatch(/Shares T.hoku/);
    expect(s.hokkaido!.message).not.toMatch(/Opens in a new window/);
  });

  it("reads a delayed row in the same markup", () => {
    // The real page with Yamagata's status box swapped for a delay (no live delay was on the page that day).
    const row = /(Yamagata Shinkansen<\/span>[\s\S]*?<div class="rosen_infoBox">)[\s\S]*?(<\/div>\s*<\/div>\s*<\/div>)/;
    const html = fixture.replace(row, '$1<div class="status delay"><p class="statusIcon"><img src="/x.svg" alt="Delays"></p><p>Delays of up to 40 minutes between Fukushima and Shinjo due to snow.</p></div>$2');
    expect(html).not.toBe(fixture);
    const r = byLine(html);
    expect(r.yamagata).toMatchObject({ kind: "delayed", delayMinutes: 40 });
    expect(r.yamagata!.message).toMatch(/Fukushima and Shinjo/);
    expect(r.tohoku!.kind).toBe("normal");
  });
});

describe("parseJrEastHtml — synthetic pages", () => {
  it("parses a list-based layout with a 'X minutes or more' delay", () => {
    const html = `<html><body><ul class="lines">
      <li><h3>Tōhoku Shinkansen</h3><p><span class="icon" title="Delayed"></span>
        Due to an equipment check near Sendai, inbound trains are delayed 30 minutes or more.</p></li>
      <li><h3>Jōetsu Shinkansen</h3><p>Trains are running normally.</p></li>
    </ul></body></html>`;
    const s = byLine(html);
    expect(s.tohoku).toMatchObject({ kind: "delayed", delayMinutes: 30 });
    expect(s.hokkaido).toMatchObject({ kind: "delayed", delayMinutes: 30 });
    expect(s.joetsu!.kind).toBe("normal");
    // lines missing from the page are unknown (fail safe), not normal
    expect(s.akita!.kind).toBe("unknown");
  });

  it("parses suspension", () => {
    const html = `<div><div class="row"><b>Hokuriku Shinkansen</b>
      <div>Operations between Itoigawa and Joetsumyoko are suspended due to heavy snow.</div></div>
      <div class="row"><b>Akita Shinkansen</b><div>Normal operation</div></div></div>`;
    const s = byLine(html);
    expect(s.hokuriku!.kind).toBe("suspended");
    expect(s.akita!.kind).toBe("normal");
  });

  it("delayed without a number keeps delayMinutes null", () => {
    const s = byLine(`<table><tr><th>Yamagata Shinkansen</th><td>Some trains are delayed.</td></tr></table>`);
    expect(s.yamagata).toMatchObject({ kind: "delayed", delayMinutes: null });
  });

  it("uses a dedicated Hokkaido entry when present", () => {
    const s = byLine(`<table>
      <tr><th>Tohoku Shinkansen</th><td>Normal operation</td></tr>
      <tr><th>Hokkaido Shinkansen</th><td>Delayed by up to 1 hour</td></tr></table>`);
    expect(s.tohoku!.kind).toBe("normal");
    expect(s.hokkaido).toMatchObject({ kind: "delayed", delayMinutes: 60 });
  });

  it("whole-page 'all lines running normally' with no per-line rows", () => {
    const s = byLine(`<body><p>All Shinkansen lines are running normally.</p></body>`);
    expect(Object.values(s).every((v) => v.kind === "normal")).toBe(true);
  });

  it("throws on unrecognizable markup (aggregator turns it into unknown)", () => {
    expect(() => parseJrEastHtml("<html><body><p>Maintenance</p></body></html>", at)).toThrow();
  });
});

describe("JrEastProvider", () => {
  it("sends the User-Agent and parses", async () => {
    let ua: string | undefined;
    const p = new JrEastProvider(async (_url, init) => {
      ua = new Headers(init?.headers).get("user-agent") ?? undefined;
      return new Response(fixture, { status: 200 });
    }, "https://example.invalid", () => at);
    const res = await p.fetchStatuses();
    expect(ua).toBe("Shinkansleep/0.1 (status checker)");
    expect(res).toHaveLength(6);
  });

  it("throws on HTTP errors", async () => {
    const p = new JrEastProvider(async () => new Response("nope", { status: 503 }));
    await expect(p.fetchStatuses()).rejects.toThrow(/503/);
  });
});
