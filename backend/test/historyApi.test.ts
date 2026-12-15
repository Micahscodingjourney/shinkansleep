import { describe, expect, it } from "vitest";
import { StatusAggregator } from "../src/aggregator.js";
import { createApp } from "../src/app.js";
import { HistoryRecorder } from "../src/history/recorder.js";
import { MemoryHistoryStore } from "../src/history/store.js";
import { MemoryReportStore } from "../src/reports/store.js";
import { InMemoryDeviceStore } from "../src/store/devices.js";
import { FakeProvider, quiet, status } from "./helpers.js";
import { at, lineObs, noticeObs, T0, trainObs, weatherObs } from "./historyFixtures.js";

const NOW = new Date(T0 + 60 * 60_000); // 07:00Z

async function setup(opts: { exportToken?: string | null; cronToken?: string | null; failStore?: boolean } = {}) {
  const store = new MemoryHistoryStore();
  await store.appendLines([lineObs(0, "tohoku"), lineObs(10, "tohoku", "delayed", 25), lineObs(10, "tokaido")]);
  await store.appendTrains([trainObs(5, "tokaido", "1", 3)]);
  await store.appendWeather([weatherObs(5, "sendai", ["tohoku"])]);
  await store.appendNotices([noticeObs(10, "tohoku", "Snow near Sendai")]);
  if (opts.failStore) store.queryLines = async () => { throw new Error("db down"); };
  const reports = new MemoryReportStore();
  await reports.add({ id: "00000000-0000-4000-8000-000000000001", receivedAt: at(20), line: "tohoku", kind: "slow", station: null, deviceHash: "h" });
  const aggregator = new StatusAggregator([new FakeProvider("jreast", ["tohoku"], () => [status("tohoku", "normal", null, "jreast")])], { logger: quiet });
  const recorder = new HistoryRecorder(store, aggregator, { now: () => NOW, logger: { log: () => {}, warn: () => {} } });
  const app = createApp({
    aggregator,
    store: new InMemoryDeviceStore(),
    now: () => NOW,
    history: { store, recorder, reports, exportToken: opts.exportToken ?? null, cronToken: opts.cronToken ?? null, logger: { error: () => {} } },
  });
  return { app, store };
}

type Body = { error?: string; count: number; observations: Array<Record<string, unknown>>; from: string; to: string; truncated: boolean };

describe("GET /v1/history/*", () => {
  it("defaults to the last 24 h and returns rows oldest first", async () => {
    const { app } = await setup();
    const res = await app.request("/v1/history/lines");
    expect(res.status).toBe(200);
    const b = (await res.json()) as Body;
    expect(b.from).toBe(new Date(NOW.getTime() - 86_400_000).toISOString());
    expect(b.to).toBe(NOW.toISOString());
    expect(b.observations.map((o) => [o.line, o.kind])).toEqual([["tohoku", "normal"], ["tohoku", "delayed"], ["tokaido", "normal"]]);
  });

  it("filters by line, range and limit", async () => {
    const { app } = await setup();
    const res = await app.request(`/v1/history/lines?line=tohoku&from=${at(5)}&to=${encodeURIComponent("2026-12-15T16:00:00+09:00")}&limit=1`);
    const b = (await res.json()) as Body;
    expect(b.observations).toEqual([lineObs(10, "tohoku", "delayed", 25)]);
    expect(b.truncated).toBe(true);
  });

  it("serves trains, weather and notices", async () => {
    const { app } = await setup();
    expect(((await (await app.request("/v1/history/trains?line=tokaido")).json()) as Body).count).toBe(1);
    expect(((await (await app.request("/v1/history/weather?line=tohoku")).json()) as Body).count).toBe(1);
    expect(((await (await app.request("/v1/history/notices?from=2026-12-15")).json()) as Body).observations[0]).toMatchObject({ message: "Snow near Sendai" });
  });

  it.each([
    ["unknown line", "line=maglev", "invalid_query"],
    ["bad date", "from=yesterday", "invalid_query"],
    ["limit too big", "limit=5001", "invalid_query"],
    ["limit zero", "limit=0", "invalid_query"],
    ["limit not a number", "limit=abc", "invalid_query"],
    ["from after to", `from=${at(30)}&to=${at(10)}`, "invalid_range"],
    ["range over 31 days", "from=2026-11-01T00:00:00Z&to=2026-12-15T00:00:00Z", "invalid_range"],
  ])("400 on %s", async (_name, qs, error) => {
    const { app } = await setup();
    const res = await app.request(`/v1/history/lines?${qs}`);
    expect(res.status).toBe(400);
    expect(((await res.json()) as Body).error).toBe(error);
  });

  it("accepts exactly 31 days and limit 5000", async () => {
    const { app } = await setup();
    const res = await app.request("/v1/history/trains?from=2026-11-14T00:00:00Z&to=2026-12-15T00:00:00Z&limit=5000");
    expect(res.status).toBe(200);
  });

  it("503, not 500, when the store fails", async () => {
    const { app } = await setup({ failStore: true });
    const res = await app.request("/v1/history/lines");
    expect(res.status).toBe(503);
    expect(await res.json()).toEqual({ error: "history_unavailable" });
  });

  it("history routes are absent when not configured", async () => {
    const app = createApp({ aggregator: new StatusAggregator([], { logger: quiet }), store: new InMemoryDeviceStore() });
    expect((await app.request("/v1/history/lines")).status).toBe(404);
    expect((await app.request("/v1/cron/tick")).status).toBe(404);
  });
});

describe("GET /v1/history/export", () => {
  const auth = (t: string) => ({ headers: { Authorization: `Bearer ${t}` } });

  it("404 when HISTORY_EXPORT_TOKEN is unset", async () => {
    const { app } = await setup();
    expect((await app.request("/v1/history/export", auth("x"))).status).toBe(404);
  });

  it("401 without or with a wrong token", async () => {
    const { app } = await setup({ exportToken: "s3cret" });
    expect((await app.request("/v1/history/export")).status).toBe(401);
    expect((await app.request("/v1/history/export", auth("nope"))).status).toBe(401);
  });

  it("streams NDJSON of every table plus crowd reports", async () => {
    const { app } = await setup({ exportToken: "s3cret" });
    const res = await app.request(`/v1/history/export?from=${at(0)}&to=${at(60)}`, auth("s3cret"));
    expect(res.status).toBe(200);
    expect(res.headers.get("content-type")).toContain("application/x-ndjson");
    const rows = (await res.text()).trim().split("\n").map((l) => JSON.parse(l) as Record<string, unknown>);
    expect(rows.map((r) => r.type)).toEqual(["line", "line", "line", "train", "weather", "notice", "report"]);
    expect(rows[1]).toMatchObject({ type: "line", line: "tohoku", kind: "delayed", delayMinutes: 25 });
    expect(rows[6]).toMatchObject({ type: "report", kind: "slow", deviceHash: "h" });
  });

  it("filters by types and validates them", async () => {
    const { app } = await setup({ exportToken: "s3cret" });
    const res = await app.request(`/v1/history/export?from=${at(0)}&to=${at(60)}&types=train,notice`, auth("s3cret"));
    expect((await res.text()).trim().split("\n").map((l) => JSON.parse(l).type)).toEqual(["train", "notice"]);
    expect((await app.request("/v1/history/export?types=bogus", auth("s3cret"))).status).toBe(400);
    expect((await app.request("/v1/history/export?from=2025-01-01&to=2026-12-15", auth("s3cret"))).status).toBe(400);
  });
});

describe("/v1/cron/tick", () => {
  it("404 when CRON_TOKEN is unset, 401 on a bad token", async () => {
    expect((await (await setup()).app.request("/v1/cron/tick", { method: "POST" })).status).toBe(404);
    const { app } = await setup({ cronToken: "tick" });
    expect((await app.request("/v1/cron/tick", { method: "POST", headers: { Authorization: "Bearer tock" } })).status).toBe(401);
    expect((await app.request("/v1/cron/tick", { method: "POST", headers: { Authorization: "tick" } })).status).toBe(401);
  });

  it("runs a recording pass (GET or POST)", async () => {
    const { app, store } = await setup({ cronToken: "tick" });
    const res = await app.request("/v1/cron/tick", { method: "POST", headers: { Authorization: "Bearer tick" } });
    expect(res.status).toBe(200);
    const b = (await res.json()) as { ok: boolean; result: { lines: number; observedAt: string } };
    expect(b.ok).toBe(true);
    expect(b.result.observedAt).toBe(NOW.toISOString());
    expect(b.result.lines).toBeGreaterThan(0);
    const rows = await store.queryLines({ from: NOW, to: new Date(NOW.getTime() + 1), limit: 100 });
    expect(rows.find((r) => r.line === "tohoku")).toMatchObject({ kind: "normal", source: "jreast" });
    expect((await app.request("/v1/cron/tick", { headers: { Authorization: "Bearer tick" } })).status).toBe(200);
  });
});
