import { describe, expect, it } from "vitest";
import { listOptions, OPTIONS } from "../../src/ai/options.js";

describe("curated options", () => {
  it("has unique ids and bilingual text", () => {
    expect(new Set(OPTIONS.map((o) => o.id)).size).toBe(OPTIONS.length);
    for (const o of OPTIONS) expect(o.textEn.length > 0 && o.textJa.length > 0).toBe(true);
  });
  it("offers parallel lines on commuter disruptions", () => {
    const ids = listOptions("yamanote", "suspended", null).map((o) => o.id);
    expect(ids).toContain("alt_yamanote_keihin");
    expect(ids).toContain("furikae_commuter");
    expect(listOptions("keikyuMain", "delayed", 20).map((o) => o.id)).toContain("alt_tokyo_yokohama");
  });
  it("keeps small commuter delays to general advice", () => {
    const ids = listOptions("chuoRapid", "delayed", 10).map((o) => o.id);
    expect(ids).not.toContain("alt_chuo");
  });
});
