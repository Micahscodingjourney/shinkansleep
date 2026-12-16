import { LINES } from "../src/types.js";
import { describe, expect, it } from "vitest";
import { StatusAggregator } from "../src/aggregator.js";
import { createApp } from "../src/app.js";
import type { CrowdReport } from "../src/history/types.js";
import { TokenBucketLimiter } from "../src/reports/rateLimit.js";
import { hashDeviceId, ReportService } from "../src/reports/service.js";
import { MemoryReportStore } from "../src/reports/store.js";
import { EVIDENCE_SCALE, evidenceLevel, summarizeReports } from "../src/reports/summary.js";
import { InMemoryDeviceStore } from "../src/store/devices.js";
import { FakeProvider, quiet, status } from "./helpers.js";

const NOW = new Date("2026-12-15T06:30:00.000Z");
const ago = (min: number) => new Date(NOW.getTime() - min * 60_000).toISOString();
let n = 0;
const rep = (kind: CrowdReport["kind"], minAgo: number, device = `d${n++}`, line: CrowdReport["line"] = "tohoku"): CrowdReport => ({
  id: `id-${n++}`, receivedAt: ago(minAgo), line, kind, station: null, deviceHash: device,
});
const DEV = (i: number) => `6f1d2c3b-0a4e-4f5a-9b8c-${String(i).padStart(12, "0")}`;

describe("summarizeReports", () => {
  it("empty → zero evidence", () => {
    const s = summarizeReports([], "tohoku", NOW);
    expect(s).toMatchObject({ total: 0, evidence: 0, level: "none", lastReportAt: null, windowMinutes: 30, halfLifeMinutes: 10 });
    expect(s.counts).toEqual({ not_moving: 0, slow: 0, crowded: 0, resumed: 0 });
  });

  it("weights halve every 10 minutes", () => {
    const s = summarizeReports([rep("not_moving", 0), rep("not_moving", 10), rep("slow", 20)], "tohoku", NOW);
    expect(s.counts).toEqual({ not_moving: 2, slow: 1, crowded: 0, resumed: 0 });
    expect(s.weighted).toEqual({ not_moving: 1.5, slow: 0.25, crowded: 0, resumed: 0 });
    // net = 1.5·1 + 0.25·0.6 = 1.65
    expect(s.evidence).toBeCloseTo(1 - Math.exp(-1.65 / EVIDENCE_SCALE), 3);
    expect(s.level).toBe("weak");
    expect(s.lastReportAt).toBe(ago(0));
  });

  it("ignores other lines, reports older than 30 min and future reports", () => {
    const s = summarizeReports([rep("slow", 31), rep("slow", 5, "x", "tokaido"), rep("slow", -1)], "tohoku", NOW);
    expect(s.total).toBe(0);
  });

  it("counts one report per device and kind (latest wins)", () => {
    const s = summarizeReports([rep("not_moving", 20, "same"), rep("not_moving", 0, "same"), rep("slow", 0, "same")], "tohoku", NOW);
    expect(s.counts).toEqual({ not_moving: 1, slow: 1, crowded: 0, resumed: 0 });
    expect(s.weighted.not_moving).toBe(1);
  });

  it("resumed reports cancel disruption evidence; never below 0", () => {
    const s = summarizeReports([rep("not_moving", 0), rep("resumed", 0), rep("resumed", 0)], "tohoku", NOW);
    expect(s.evidence).toBe(0);
    expect(s.level).toBe("none");
  });

  it("many fresh not_moving reports → strong", () => {
    const s = summarizeReports(Array.from({ length: 6 }, () => rep("not_moving", 0)), "tohoku", NOW);
    expect(s.evidence).toBeCloseTo(1 - Math.exp(-2), 3);
    expect(s.level).toBe("strong");
  });

  it("levels", () => {
    expect([0, 0.19, 0.2, 0.49, 0.5, 0.79, 0.8, 1].map(evidenceLevel)).toEqual(["none", "none", "weak", "weak", "moderate", "moderate", "strong", "strong"]);
  });
});

describe("TokenBucketLimiter", () => {
  it("allows a burst, then refills over time", () => {
    let t = 0;
    const l = new TokenBucketLimiter(2, 1 / 60, () => t);
    expect(l.take("k")).toBe(0);
    expect(l.take("k")).toBe(0);
    expect(l.take("k")).toBe(60);
    t += 30_000;
    expect(l.take("k")).toBe(30);
    t += 30_000;
    expect(l.take("k")).toBe(0);
    expect(l.take("other")).toBe(0);
  });

  it("evicts least-recently-used keys beyond maxKeys", () => {
    const l = new TokenBucketLimiter(1, 1 / 60, () => 0, 2);
    l.take("a");
    l.take("b");
    l.take("c"); // evicts a
    expect(l.check("a")).toBe(0);
    expect(l.check("c")).toBeGreaterThan(0);
  });
});

describe("ReportService", () => {
  function svc(start = NOW.getTime()) {
    let t = start;
    const store = new MemoryReportStore();
    const service = new ReportService(store, { now: () => new Date(t) });
    return { store, service, advance: (min: number) => { t += min * 60_000; } };
  }

  it("stores a hashed device id, never the raw one", async () => {
    const { service, store } = svc();
    const r = await service.submit({ line: "tohoku", kind: "slow", deviceId: DEV(1), station: "Sendai" }, "1.2.3.4");
    expect(r.ok).toBe(true);
    const [saved] = await store.list({ from: new Date(0), to: new Date(NOW.getTime() + 1) });
    expect(saved).toMatchObject({ line: "tohoku", kind: "slow", station: "Sendai", deviceHash: hashDeviceId(DEV(1)) });
    expect(JSON.stringify(saved)).not.toContain(DEV(1));
    expect(hashDeviceId(DEV(1).toUpperCase())).toBe(hashDeviceId(DEV(1)));
  });

  it("rejects the same device+line+kind within 10 min, then accepts", async () => {
    const { service, advance } = svc();
    const input = { line: "tohoku" as const, kind: "not_moving" as const, deviceId: DEV(2) };
    expect((await service.submit(input, "ip")).ok).toBe(true);
    advance(4);
    expect(await service.submit(input, "ip")).toEqual({ ok: false, error: "duplicate", retryAfterSec: 360 });
    expect((await service.submit({ ...input, kind: "resumed" }, "ip")).ok).toBe(true);
    expect((await service.submit({ ...input, line: "akita" }, "ip")).ok).toBe(true);
    advance(6);
    expect((await service.submit(input, "ip")).ok).toBe(true);
  });

  it("rate limits per device (burst 5) and per IP (burst 30)", async () => {
    const { service } = svc();
    const kinds = ["not_moving", "slow", "crowded", "resumed"] as const;
    const lines = ["tohoku", "akita"] as const;
    const results = [];
    for (let i = 0; i < 6; i++) results.push(await service.submit({ line: lines[i % 2]!, kind: kinds[Math.floor(i / 2)]!, deviceId: DEV(3) }, `ip${i}`));
    expect(results.slice(0, 5).every((r) => r.ok)).toBe(true);
    expect(results[5]).toEqual({ ok: false, error: "rate_limited", retryAfterSec: 120 });

    const { service: s2 } = svc();
    let last;
    for (let i = 0; i < 31; i++) last = await s2.submit({ line: "tohoku", kind: "slow", deviceId: DEV(100 + i) }, "same-ip");
    expect(last).toMatchObject({ ok: false, error: "rate_limited" });
  });
});

describe("POST /v1/reports and GET /v1/reports/summary", () => {
  function app() {
    let t = NOW.getTime();
    const store = new MemoryReportStore();
    const reports = new ReportService(store, { now: () => new Date(t) });
    const aggregator = new StatusAggregator(
      [new FakeProvider("jreast", ["tohoku", "akita"], () => [status("tohoku", "normal", null, "jreast"), status("akita", "normal", null, "jreast")])],
      { logger: quiet },
    );
    const a = createApp({ aggregator, store: new InMemoryDeviceStore(), reports });
    return { app: a, store, advance: (min: number) => { t += min * 60_000; } };
  }
  const post = (body: unknown, ip = "9.9.9.9") => ({
    method: "POST",
    headers: { "Content-Type": "application/json", "X-Forwarded-For": `${ip}, 10.0.0.1` },
    body: typeof body === "string" ? body : JSON.stringify(body),
  });

  it("201 with the stored report", async () => {
    const { app: a } = app();
    const res = await a.request("/v1/reports", post({ line: "tohoku", kind: "slow", station: " Sendai ", deviceId: DEV(1) }));
    expect(res.status).toBe(201);
    const b = (await res.json()) as Record<string, unknown>;
    expect(b).toMatchObject({ line: "tohoku", kind: "slow", station: "Sendai", receivedAt: NOW.toISOString() });
    expect(b).not.toHaveProperty("deviceId");
    expect(b).not.toHaveProperty("deviceHash");
  });

  it.each([
    ["invalid JSON", "{", "invalid_json"],
    ["unknown line", { line: "maglev", kind: "slow", deviceId: DEV(1) }, "invalid_body"],
    ["unknown kind", { line: "tohoku", kind: "on_fire", deviceId: DEV(1) }, "invalid_body"],
    ["deviceId not a uuid", { line: "tohoku", kind: "slow", deviceId: "abc" }, "invalid_body"],
    ["missing deviceId", { line: "tohoku", kind: "slow" }, "invalid_body"],
    ["station too long", { line: "tohoku", kind: "slow", deviceId: DEV(1), station: "x".repeat(61) }, "invalid_body"],
  ])("400 on %s", async (_n, body, error) => {
    const res = await app().app.request("/v1/reports", post(body));
    expect(res.status).toBe(400);
    expect(((await res.json()) as { error: string }).error).toBe(error);
  });

  it("409 on duplicate and 429 when rate limited, with Retry-After", async () => {
    const { app: a } = app();
    const body = { line: "tohoku", kind: "slow", deviceId: DEV(5) };
    expect((await a.request("/v1/reports", post(body))).status).toBe(201);
    const dup = await a.request("/v1/reports", post(body));
    expect(dup.status).toBe(409);
    expect(dup.headers.get("retry-after")).toBe("600");
    for (let i = 0; i < 29; i++) await a.request("/v1/reports", post({ line: "akita", kind: "slow", deviceId: DEV(200 + i) }, "5.5.5.5"));
    const limited = await a.request("/v1/reports", post({ line: "akita", kind: "slow", deviceId: DEV(300) }, "5.5.5.5"));
    expect(limited.status).toBe(201); // 30th from this IP is still within the burst
    const over = await a.request("/v1/reports", post({ line: "akita", kind: "slow", deviceId: DEV(301) }, "5.5.5.5"));
    expect(over.status).toBe(429);
    expect(Number(over.headers.get("retry-after"))).toBeGreaterThan(0);
  });

  it("summary for one line and for all lines", async () => {
    const { app: a, advance } = app();
    await a.request("/v1/reports", post({ line: "tohoku", kind: "not_moving", deviceId: DEV(1) }));
    advance(10);
    await a.request("/v1/reports", post({ line: "tohoku", kind: "not_moving", deviceId: DEV(2) }));
    const one = (await (await a.request("/v1/reports/summary?line=tohoku")).json()) as Record<string, unknown>;
    expect(one).toMatchObject({ line: "tohoku", total: 2, counts: { not_moving: 2, slow: 0, crowded: 0, resumed: 0 }, weighted: { not_moving: 1.5 } });
    const all = (await (await a.request("/v1/reports/summary")).json()) as { lines: Array<{ line: string; total: number }> };
    expect(all.lines).toHaveLength(LINES.length);
    expect(all.lines.find((l) => l.line === "akita")!.total).toBe(0);
    expect((await a.request("/v1/reports/summary?line=maglev")).status).toBe(400);
  });

  it("adds an informational `crowd` field to /v1/status only for lines with recent reports", async () => {
    const { app: a } = app();
    await a.request("/v1/reports", post({ line: "tohoku", kind: "not_moving", deviceId: DEV(1) }));
    const snap = (await (await a.request("/v1/status")).json()) as { lines: Array<Record<string, unknown>> };
    const tohoku = snap.lines.find((l) => l.line === "tohoku")!;
    expect(tohoku.kind).toBe("normal"); // official data unchanged
    expect(tohoku.crowd).toMatchObject({ total: 1, level: "weak", counts: { not_moving: 1 } });
    expect(snap.lines.find((l) => l.line === "akita")).not.toHaveProperty("crowd");
    const single = (await (await a.request("/v1/status/tohoku")).json()) as Record<string, unknown>;
    expect(single.crowd).toMatchObject({ total: 1 });
    // The aggregator's cached snapshot is not mutated.
    const again = (await (await a.request("/v1/status/akita")).json()) as Record<string, unknown>;
    expect(again).not.toHaveProperty("crowd");
  });

  it("/v1/status still answers if the report store fails", async () => {
    const { app: a, store } = app();
    store.list = async () => { throw new Error("db down"); };
    const res = await a.request("/v1/status");
    expect(res.status).toBe(200);
    expect(((await (await a.request("/v1/reports/summary")).json()) as { error: string }).error).toBe("reports_unavailable");
  });
});
