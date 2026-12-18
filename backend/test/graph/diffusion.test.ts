import { describe, expect, it } from "vitest";
import { diffuse, hopsFor, type LineNow, persistence, severity } from "../../src/ml/graph/diffusion.js";
import { network } from "../../src/ml/graph/network.js";
import type { LineId } from "../../src/types.js";

const net = network();
const li = (l: LineId) => net.lineIndex.get(l)!;
const states = (m: Partial<Record<LineId, LineNow>>) => new Map(Object.entries(m) as [LineId, LineNow][]);
const prior = () => 0.02;

describe("diffusion baseline", () => {
  it("serves the prior when nothing is delayed", () => {
    const d = diffuse(net, states({}), prior);
    for (const row of d.p) for (const p of row) expect(p).toBeCloseTo(0.02, 10);
    expect(d.upstream.every((u) => u.length === 0)).toBe(true);
  });

  it("lets a delay persist on its own line, decaying with the horizon", () => {
    const d = diffuse(net, states({ yamanote: { kind: "delayed", delayMinutes: 20 } }), prior);
    const [p15, p30, p60] = d.p[li("yamanote")]!;
    expect(p15).toBeGreaterThan(p30!);
    expect(p30).toBeGreaterThan(p60!);
    expect(p15).toBeCloseTo(1 - 0.98 * (1 - Math.exp(-15 / 45)), 10);
  });

  it("spreads a Fukutoshin delay onto the Tōyoko line through Shibuya, more than onto a transfer-only line", () => {
    const d = diffuse(net, states({ metroFukutoshin: { kind: "delayed", delayMinutes: 30 } }), prior);
    const toyoko = d.p[li("tokyuToyoko")]!;
    const ginza = d.p[li("metroGinza")]!;
    expect(toyoko[1]).toBeGreaterThan(0.3);
    expect(toyoko[1]).toBeGreaterThan(ginza[1]!);
    expect(ginza[1]).toBeGreaterThan(0.02);
    expect(d.upstream[li("tokyuToyoko")]![0]).toMatchObject({ line: "metroFukutoshin", delayMin: 30, via: "shibuya" });
    // A line far away is untouched at 15 min (one hop) but may be reached later.
    expect(d.p[li("kyushu")]![0]).toBeCloseTo(0.02, 10);
  });

  it("names the station on the user's line where the delay arrives", () => {
    const d = diffuse(net, states({ yamanote: { kind: "suspended", delayMinutes: null } }), prior);
    const up = d.upstream[li("tokaidoLine")]!;
    expect(up[0]?.line).toBe("yamanote");
    expect(["tokyo", "shimbashi", "shinagawa"]).toContain(up[0]?.via);
    expect(up[0]?.delayMin).toBeNull();
  });

  it("ignores delays under 10 min, notices and unknown states", () => {
    const d = diffuse(net, states({ metroFukutoshin: { kind: "delayed", delayMinutes: 5 }, metroHanzomon: { kind: "notice", delayMinutes: null }, metroGinza: { kind: "unknown", delayMinutes: null } }), prior);
    for (const row of d.p) for (const p of row) expect(p).toBeCloseTo(0.02, 10);
  });

  it("has documented constants", () => {
    expect(severity({ kind: "suspended", delayMinutes: null })).toBe(1);
    expect(severity({ kind: "delayed", delayMinutes: null })).toBe(0.5);
    expect(severity({ kind: "delayed", delayMinutes: 12 })).toBe(0.4);
    expect(severity({ kind: "delayed", delayMinutes: 90 })).toBe(1);
    expect(persistence({ kind: "suspended", delayMinutes: null }, 120)).toBeCloseTo(Math.exp(-1), 10);
    expect([15, 30, 60].map(hopsFor)).toEqual([1, 2, 3]);
  });

  it("stays a probability", () => {
    const all = states(Object.fromEntries(net.lines.map((l) => [l, { kind: "suspended", delayMinutes: null }])) as Record<LineId, LineNow>);
    const d = diffuse(net, all, () => 0.5);
    for (const row of d.p) for (const p of row) expect(p >= 0 && p <= 1).toBe(true);
  });
});
