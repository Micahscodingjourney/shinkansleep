import { describe, expect, it } from "vitest";
import { StatusAggregator } from "../src/aggregator.js";
import { LINES } from "../src/types.js";
import { FakeProvider, quiet, status } from "./helpers.js";

function clock(start = Date.parse("2026-12-14T21:50:00Z")) {
  let t = start;
  return { now: () => new Date(t), advance: (ms: number) => (t += ms) };
}

describe("StatusAggregator", () => {
  it("returns every line, unknown where nothing covers it", async () => {
    const p = new FakeProvider("a", ["tohoku"], () => [status("tohoku", "normal")]);
    const snap = await new StatusAggregator([p], { logger: quiet }).getAll();
    expect(snap.lines.map((l) => l.line)).toEqual([...LINES]);
    expect(snap.lines.find((l) => l.line === "tohoku")!.kind).toBe("normal");
    expect(snap.lines.find((l) => l.line === "tokaido")!.kind).toBe("unknown");
  });

  it("caches for 60 s and dedupes concurrent calls", async () => {
    const c = clock();
    const p = new FakeProvider("a", ["tohoku"], () => [status("tohoku", "normal")]);
    const agg = new StatusAggregator([p], { now: c.now, logger: quiet });
    await Promise.all([agg.getAll(), agg.getAll(), agg.get("tohoku")]);
    expect(p.calls).toBe(1);
    c.advance(59_000);
    await agg.getAll();
    expect(p.calls).toBe(1);
    c.advance(2_000);
    await agg.getAll();
    expect(p.calls).toBe(2);
  });

  it("a throwing provider yields unknown, never throws", async () => {
    const p = new FakeProvider("jreast", ["tohoku", "akita"], () => {
      throw new Error("boom");
    });
    const agg = new StatusAggregator([p], { logger: quiet });
    const snap = await agg.getAll();
    const t = snap.lines.find((l) => l.line === "tohoku")!;
    expect(t).toMatchObject({ kind: "unknown", source: "jreast", delayMinutes: null });
    expect(t.message).toMatch(/unavailable/);
  });

  it("reuses last good result (with its original fetchedAt) for up to 10 min, then unknown", async () => {
    const c = clock();
    let fail = false;
    const p = new FakeProvider("jreast", ["tohoku"], () => {
      if (fail) throw new Error("down");
      return [{ ...status("tohoku", "delayed", 40), fetchedAt: c.now().toISOString() }];
    });
    const agg = new StatusAggregator([p], { now: c.now, logger: quiet });
    const first = await agg.get("tohoku");
    fail = true;
    c.advance(5 * 60_000);
    expect(await agg.get("tohoku")).toEqual(first);
    c.advance(6 * 60_000);
    expect((await agg.get("tohoku")).kind).toBe("unknown");
  });

  it("priority: first non-unknown wins, falls through unknowns", async () => {
    const mock = new FakeProvider("mock", ["akita"], () => [status("akita", "delayed", 25, "mock")]);
    const a = new FakeProvider("jreast", ["tohoku", "akita"], () => [status("tohoku", "unknown", null, "jreast"), status("akita", "normal", null, "jreast")]);
    const b = new FakeProvider("odpt", ["tohoku"], () => [status("tohoku", "delayed", 30, "odpt")]);
    const snap = await new StatusAggregator([mock, a, b], { logger: quiet }).getAll();
    expect(snap.lines.find((l) => l.line === "akita")!.source).toBe("mock");
    expect(snap.lines.find((l) => l.line === "tohoku")!).toMatchObject({ kind: "delayed", source: "odpt" });
  });

  it("a disruption from a later provider beats an earlier provider's normal/notice", async () => {
    const west = new FakeProvider("jrwest", ["hokuriku", "sanyo"], () => [status("hokuriku", "normal", null, "jrwest"), status("sanyo", "notice", null, "jrwest")]);
    const east = new FakeProvider("jreast", ["hokuriku"], () => [status("hokuriku", "delayed", 40, "jreast")]);
    const central = new FakeProvider("jrcentral", ["sanyo"], () => [status("sanyo", "normal", null, "jrcentral")]);
    const snap = await new StatusAggregator([west, central, east], { logger: quiet }).getAll();
    expect(snap.lines.find((l) => l.line === "hokuriku")!).toMatchObject({ kind: "delayed", source: "jreast" });
    // notice and normal rank the same: priority order decides
    expect(snap.lines.find((l) => l.line === "sanyo")!).toMatchObject({ kind: "notice", source: "jrwest" });
  });

  it("an authoritative provider (mock) wins even over a disruption", async () => {
    const mock = Object.assign(new FakeProvider("mock", ["tohoku"], () => [status("tohoku", "normal", null, "mock")]), { authoritative: true });
    const real = new FakeProvider("jreast", ["tohoku"], () => [status("tohoku", "suspended", null, "jreast")]);
    const snap = await new StatusAggregator([mock, real], { logger: quiet }).getAll();
    expect(snap.lines.find((l) => l.line === "tohoku")!.source).toBe("mock");
  });

  it("times out slow providers", async () => {
    const p = new FakeProvider("slow", ["tohoku"], () => new Promise(() => {}));
    // provider ignores the abort signal entirely; aggregator must still settle
    const agg = new StatusAggregator([p], { timeoutMs: 20, logger: quiet });
    const s = await agg.get("tohoku");
    expect(s.kind).toBe("unknown");
  });
});
