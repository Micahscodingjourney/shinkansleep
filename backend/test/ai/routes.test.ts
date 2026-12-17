import { describe, expect, it } from "vitest";
import { StatusAggregator } from "../../src/aggregator.js";
import { DisruptionService, CrowdService } from "../../src/ai/service.js";
import { simulatedClaude } from "../../src/ai/simulated.js";
import { createApp } from "../../src/app.js";
import { MemoryKeyValueStore } from "../../src/history/kv.js";
import { MemoryHistoryStore } from "../../src/history/store.js";
import { KvModelArtifactStore } from "../../src/ml/artifact.js";
import { DelayDistributionService } from "../../src/ml/distributionService.js";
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
  const commuter = new FakeProvider("jreastkanto", ["yamanote", "chuoRapid"], () => [
    { ...status("yamanote", "delayed", null, "jreast"), message: "人身事故の影響で、山手線は運転を見合わせていましたが、運転を再開し、遅れが出ています。" },
    status("chuoRapid", "normal", null, "jreast"),
  ]);
  const aggregator = new StatusAggregator([provider, commuter], { logger: quiet });
  const history = new MemoryHistoryStore({ capacity: 400_000, logger: quiet });
  const kv = new MemoryKeyValueStore();
  const artifacts = new KvModelArtifactStore(kv);
  const predictor = new DelayPredictor({ history, weather: new StaticWeatherClient(), artifacts, now: () => NOW, logger: quiet });
  const disruptions = new DisruptionService({ aggregator, history, predictor, llm: opts.llm ? simulatedClaude("good") : null, maxCallsPerHour: opts.maxCallsPerHour, now: () => NOW, logger: { ...quiet, error: () => {} } });
  const crowd = new CrowdService({ reports: new MemoryReportStore(), history, kv, aggregator, predictor, now: () => NOW });
  const distributions = new DelayDistributionService({ predictor, history, aggregator, kv, now: () => NOW, persistence: (l, e, d) => disruptions.persistence(l, e, d), logger: quiet });
  const app = createApp({
    aggregator,
    store: new InMemoryDeviceStore(),
    now: () => NOW,
    forecast: { predictor, adminToken: opts.adminToken === undefined ? ADMIN : opts.adminToken, retrain: (o) => retrain({ history, artifacts, now: () => NOW, logger: quiet }, { days: o.days }), distributions, logger: { error: () => {} } },
    ai: { disruptions, crowd, logger: { error: () => {} } },
  });
  return { app, history, predictor, disruptions, artifacts, aggregator, distributions };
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

describe("GET /v1/delay-distribution", () => {
  type Body = { line: string; at: string; bins: number[]; probabilities: number[]; source: string; coverage: number | null; modelVersion: string; generatedAt: string };
  const get = async (app: ReturnType<typeof setup>["app"], q: string) => app.request(`/v1/delay-distribution?${q}`);

  it("serves a Shinkansen distribution from the ordinal forecast with exactly the contract fields", async () => {
    const { app } = setup();
    const at = "2026-12-15T09:00:00.000Z";
    const res = await get(app, `line=sanyo&at=${encodeURIComponent(at)}`);
    expect(res.status).toBe(200);
    const b = (await res.json()) as Body;
    expect(Object.keys(b).sort()).toEqual(["at", "bins", "coverage", "generatedAt", "line", "modelVersion", "probabilities", "source"]);
    expect(b).toMatchObject({ line: "sanyo", at, bins: [0, 5, 10, 15, 30, 60], source: "prior", coverage: null, modelVersion: "prior-v1", generatedAt: NOW.toISOString() });
    expect(b.probabilities).toHaveLength(6);
    expect(b.probabilities.reduce((x, y) => x + y, 0)).toBeCloseTo(1, 6);
    // The class masses equal the ordinal forecast's exceedance probabilities.
    const fc = (await (await app.request(`/v1/forecast?line=sanyo&departure=${encodeURIComponent(at)}`)).json()) as { thresholds: { p: number }[] };
    const p = b.probabilities;
    expect(p[2]! + p[3]! + p[4]! + p[5]!).toBeCloseTo(fc.thresholds[0]!.p, 3);
    expect(p[4]! + p[5]!).toBeCloseTo(fc.thresholds[2]!.p, 3);
  });

  it("serves commuter lines from the empirical prior", async () => {
    const { app } = setup();
    const b = (await (await get(app, "line=chuoRapid&at=2026-12-15T08:00:00Z")).json()) as Body;
    expect(b).toMatchObject({ line: "chuoRapid", source: "prior", modelVersion: "empirical-v1" });
    expect(b.probabilities[0]).toBeGreaterThan(0.5);
  });

  it("conditions on a live delay within 60 min, not beyond", async () => {
    const { app } = setup();
    const soon = (await (await get(app, `line=yamanote&at=${new Date(NOW.getTime() + 10 * 60_000).toISOString()}`)).json()) as Body;
    expect(soon.source).toBe("live");
    expect(soon.coverage).toBeNull();
    // A commuter "delayed" without minutes means >= 15 min: most mass at or above 15 within 10 min.
    expect(soon.probabilities[3]! + soon.probabilities[4]! + soon.probabilities[5]!).toBeGreaterThan(0.7);
    const now = (await (await get(app, "line=tokaido")).json()) as Body; // at defaults to now; tokaido is +25 now
    expect(now.source).toBe("live");
    // Worst delay in [at - 5, at + 30] is at least the current 25 min: all mass at >= 15, none below.
    expect(now.probabilities[3]! + now.probabilities[4]! + now.probabilities[5]!).toBeGreaterThan(0.999);
    const later = (await (await get(app, `line=yamanote&at=${new Date(NOW.getTime() + 3 * 3_600_000).toISOString()}`)).json()) as Body;
    expect(later.source).toBe("prior");
  });

  it("404 unsupported_line for unknown lines, 400 for bad times", async () => {
    const { app } = setup();
    const r = await get(app, "line=nope&at=2026-12-15T09:00:00Z");
    expect(r.status).toBe(404);
    expect(((await r.json()) as { error: string }).error).toBe("unsupported_line");
    expect((await get(app, "line=tokaido&at=yesterday")).status).toBe(400);
    expect((await get(app, "line=tokaido&at=2027-01-15T09:00:00Z")).status).toBe(400);
    expect((await get(app, "at=2026-12-15T09:00:00Z")).status).toBe(400);
  });

  it("reports conformal state on /v1/admin/model", async () => {
    const { app } = setup();
    const body = (await (await app.request("/v1/admin/model", { headers: { Authorization: `Bearer ${ADMIN}` } })).json()) as { distributions: { conformal: Record<string, { targetCoverage: number; n: number }> } };
    expect(Object.keys(body.distributions.conformal).sort()).toEqual(["jrEastKanto", "private", "shinkansen", "subway"]);
    expect(body.distributions.conformal.shinkansen).toMatchObject({ targetCoverage: 0.9, n: 0 });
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

  it("covers commuter lines (analyst + clearance), while the ordinal forecast still 404s for them", async () => {
    const { app } = setup();
    const res = await app.request("/v1/disruptions/yamanote");
    expect(res.status).toBe(200);
    const a = (await res.json()) as { line: string; cause: string; source: string };
    expect(a).toMatchObject({ line: "yamanote", cause: "person_injury", source: "rules" });
    expect((await app.request("/v1/disruptions/chuoRapid")).status).toBe(204);
    const fc = await app.request("/v1/forecast?line=yamanote&departure=2026-12-15T09:00:00Z");
    expect(fc.status).toBe(404);
    expect(((await fc.json()) as { error: string }).error).toBe("unsupported_line");
  });

  it("attaches a clearance interval when history has past incidents", async () => {
    const { app, history } = setup();
    const syn = generateSyntheticHistory({ from: new Date(NOW.getTime() - 120 * 86_400_000), to: new Date(NOW.getTime() - 86_400_000), seed: 3, lines: ["tokaido", "sanyo", "tohoku"] });
    await history.appendLines(syn.lines);
    await history.appendNotices(syn.notices);
    const a = (await (await app.request("/v1/disruptions/tokaido")).json()) as { clearance: Record<string, unknown> };
    expect(a.clearance).toMatchObject({ coverage: 0.9 });
    expect(["conformal", "km"]).toContain(a.clearance.method);
    expect(a.clearance.lowMin as number).toBeGreaterThanOrEqual(0);
    expect(typeof a.clearance.lowAt).toBe("string");
    expect(a.clearance.intervalN as number).toBeGreaterThan(0);
    if (a.clearance.highMin !== null) expect(a.clearance.highMin as number).toBeGreaterThanOrEqual(a.clearance.lowMin as number);
    // Legacy KM fields are still there for older apps.
    expect(a.clearance).toHaveProperty("medianMin");
    expect(a.clearance).toHaveProperty("basis");
  }, 60_000);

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
