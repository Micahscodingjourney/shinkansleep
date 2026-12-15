import { describe, expect, it } from "vitest";
import { StatusAggregator } from "../../src/aggregator.js";
import { DisruptionService, CrowdService } from "../../src/ai/service.js";
import { simulatedClaude } from "../../src/ai/simulated.js";
import { createApp } from "../../src/app.js";
import { MemoryKeyValueStore } from "../../src/history/kv.js";
import { MemoryHistoryStore } from "../../src/history/store.js";
import { KvModelArtifactStore } from "../../src/ml/artifact.js";
import { DelayPredictor } from "../../src/ml/predictor.js";
import { generateSyntheticHistory } from "../../src/ml/synthetic.js";
import { retrain } from "../../src/ml/train.js";
import { StaticWeatherClient } from "../../src/ml/weatherForecast.js";
import { MemoryReportStore } from "../../src/reports/store.js";
import { InMemoryDeviceStore } from "../../src/store/devices.js";
import { FakeProvider, quiet, status } from "../helpers.js";

const NOW = new Date("2026-12-15T06:00:00Z");
const ADMIN = "admin-secret-token";

function setup(opts: { adminToken?: string | null; llm?: boolean; maxCallsPerHour?: number } = {}) {
  const provider = new FakeProvider("jrcentral", ["tokaido", "sanyo"], () => [
    { ...status("tokaido", "delayed", 25, "jrcentral"), message: "小田原駅構内での信号トラブルの影響で、列車に最大25分の遅れが出ています。" },
    status("sanyo", "normal", null, "jrcentral"),
  ]);
  const aggregator = new StatusAggregator([provider], { logger: quiet });
  const history = new MemoryHistoryStore({ capacity: 400_000, logger: quiet });
  const kv = new MemoryKeyValueStore();
  const artifacts = new KvModelArtifactStore(kv);
  const predictor = new DelayPredictor({ history, weather: new StaticWeatherClient(), artifacts, now: () => NOW, logger: quiet });
  const disruptions = new DisruptionService({ aggregator, history, predictor, llm: opts.llm ? simulatedClaude("good") : null, maxCallsPerHour: opts.maxCallsPerHour, now: () => NOW, logger: { ...quiet, error: () => {} } });
  const crowd = new CrowdService({ reports: new MemoryReportStore(), history, kv, aggregator, predictor, now: () => NOW });
  const app = createApp({
    aggregator,
    store: new InMemoryDeviceStore(),
    now: () => NOW,
    forecast: { predictor, adminToken: opts.adminToken === undefined ? ADMIN : opts.adminToken, retrain: (o) => retrain({ history, artifacts, now: () => NOW, logger: quiet }, { days: o.days }), logger: { error: () => {} } },
    ai: { disruptions, crowd, logger: { error: () => {} } },
  });
  return { app, history, predictor, disruptions, artifacts, aggregator };
}

describe("GET /v1/forecast", () => {
  it("returns prior forecasts with ordered thresholds", async () => {
    const { app } = setup();
    const res = await app.request(`/v1/forecast?line=tokaido&departure=${encodeURIComponent("2026-12-15T18:00:00+09:00")}`);
    expect(res.status).toBe(200);
    const body = (await res.json()) as { source: string; thresholds: { minutes: number; p: number }[]; drivers: unknown[] };
    expect(body.source).toBe("prior");
    expect(body.thresholds.map((t) => t.minutes)).toEqual([10, 15, 30]);
    const p = body.thresholds.map((t) => t.p);
    expect(p[0]).toBeGreaterThanOrEqual(p[1]!);
    expect(p[1]).toBeGreaterThanOrEqual(p[2]!);
  });
  it("validates the query", async () => {
    const { app } = setup();
    expect((await app.request("/v1/forecast?line=nope&departure=2026-12-15T09:00:00Z")).status).toBe(400);
    expect((await app.request("/v1/forecast?line=tokaido&departure=2026-12-25T09:00:00Z")).status).toBe(400);
  });
});

describe("admin endpoints", () => {
  it("404 without ADMIN_TOKEN, 401 with a wrong token", async () => {
    expect((await setup({ adminToken: null }).app.request("/v1/admin/retrain", { method: "POST" })).status).toBe(404);
    const { app } = setup();
    expect((await app.request("/v1/admin/retrain", { method: "POST", headers: { Authorization: "Bearer nope" } })).status).toBe(401);
    expect((await app.request("/v1/admin/model", { headers: { Authorization: `Bearer ${ADMIN}` } })).status).toBe(200);
  });

  it("retrains on synthetic history, stores the artifact and serves it after reload", async () => {
    const { app, history, predictor, artifacts } = setup();
    const syn = generateSyntheticHistory({ from: new Date(NOW.getTime() - 70 * 86_400_000), to: NOW, seed: 7, lines: ["tokaido", "tohoku", "joetsu"] });
    await history.appendLines(syn.lines);
    await history.appendTrains(syn.trains);
    await history.appendWeather(syn.weather);
    await history.appendNotices(syn.notices);
    const res = await app.request("/v1/admin/retrain?days=70", { method: "POST", headers: { Authorization: `Bearer ${ADMIN}` } });
    expect(res.status).toBe(200);
    const body = (await res.json()) as { status: string; rows: number; version: string | null };
    expect(["promoted", "kept_previous"]).toContain(body.status);
    expect(body.rows).toBeGreaterThan(1000);
    const stored = await artifacts.get();
    expect(stored?.version).toBe(body.version);
    expect(predictor.current()?.version).toBe(body.version);
    const fc = await predictor.forecast("tokaido", new Date(NOW.getTime() + 3 * 3_600_000));
    expect(fc.source).toBe(stored!.shipGate.passed ? "model" : "prior");
  }, 60_000);
});

describe("GET /v1/disruptions/:line", () => {
  it("serves the rule-based analysis, 204 for normal lines and 404 for unknown lines", async () => {
    const { app } = setup();
    const res = await app.request("/v1/disruptions/tokaido");
    expect(res.status).toBe(200);
    const a = (await res.json()) as { source: string; cause: string; summaryJa: string };
    expect(a.source).toBe("rules");
    expect(a.cause).toBe("signal");
    expect((await app.request("/v1/disruptions/sanyo")).status).toBe(204);
    expect((await app.request("/v1/disruptions/nope")).status).toBe(404);
  });

  it("replaces the cached analysis with the validated Claude analysis in the background", async () => {
    const { app, disruptions } = setup({ llm: true });
    expect(((await (await app.request("/v1/disruptions/tokaido")).json()) as { source: string }).source).toBe("rules");
    await disruptions.settle();
    expect(((await (await app.request("/v1/disruptions/tokaido")).json()) as { source: string }).source).toBe("claude");
  });

  it("respects the Claude call budget", async () => {
    const { disruptions, aggregator } = setup({ llm: true, maxCallsPerHour: 0 });
    void aggregator;
    const a = await disruptions.get("tokaido");
    await disruptions.settle();
    expect(a?.source).toBe("rules");
    expect((await disruptions.get("tokaido"))?.source).toBe("rules");
  });

  it("rate limits per IP", async () => {
    const { app } = setup();
    let last = 0;
    for (let i = 0; i < 35; i++) last = (await app.request("/v1/disruptions/sanyo", { headers: { "X-Forwarded-For": "203.0.113.9" } })).status;
    expect(last).toBe(429);
  });
});

describe("GET /v1/crowd/:line", () => {
  it("returns the fused belief", async () => {
    const res = await setup().app.request("/v1/crowd/tokaido");
    expect(res.status).toBe(200);
    const b = (await res.json()) as { pDisrupted: number; badge: string };
    expect(b.pDisrupted).toBeGreaterThan(0.9);
    expect(b.badge).toBe("none");
  });
});
