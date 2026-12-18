import { describe, expect, it } from "vitest";
import { createApp } from "../../src/app.js";
import { MemoryKeyValueStore } from "../../src/history/kv.js";
import { MemoryHistoryStore } from "../../src/history/store.js";
import { network } from "../../src/ml/graph/network.js";
import { registerGraphRoutes } from "../../src/ml/graph/routes.js";
import { DIFFUSION_VERSION, GRAPH_KV_KEY, GRAPH_UPLOAD_PATH, PropagationService } from "../../src/ml/graph/service.js";
import type { PropagationResponse, StoredGraphModel } from "../../src/ml/graph/types.js";
import { InMemoryDeviceStore } from "../../src/store/devices.js";
import { LINES, type LineId, type LineStatus } from "../../src/types.js";
import { blockHistory, persistenceWeights } from "./support.js";

const net = network();
const NOW = new Date("2026-12-18T07:05:00Z");
const TOKEN = "s3cret-admin";

function live(over: Partial<Record<LineId, Pick<LineStatus, "kind" | "delayMinutes">>>, fetchedAt = NOW.toISOString()): LineStatus[] {
  return LINES.map((line) => ({ line, kind: "normal", delayMinutes: null, message: null, source: "test", fetchedAt, ...over[line] }));
}

function setup(opts: { statuses?: LineStatus[]; history?: MemoryHistoryStore | null; token?: string | null; now?: () => Date } = {}) {
  const kv = new MemoryKeyValueStore();
  const now = opts.now ?? (() => NOW);
  const service = new PropagationService({
    kv,
    history: opts.history ?? null,
    statuses: async () => opts.statuses ?? live({}),
    prior: () => 0.03,
    now,
    logger: { log: () => {}, warn: () => {} },
  });
  const app = createApp({ aggregator: { getAll: async () => ({ generatedAt: "", lines: [] }), get: async () => live({})[0]! }, store: new InMemoryDeviceStore() });
  registerGraphRoutes(app, { service, history: opts.history ?? null, adminToken: opts.token === undefined ? TOKEN : opts.token, now, logger: { error: () => {} } });
  return { app, service, kv };
}

const upload = (weights = persistenceWeights(net), trainedThrough = "2026-12-03T00:00:00.000Z") => ({
  schemaVersion: 1,
  model: "stgnn-v1",
  createdAt: "2026-12-18T05:00:00.000Z",
  trainedThrough,
  weights,
  jobBacktest: { note: "test" },
});
const post = (app: ReturnType<typeof setup>["app"], body: unknown, token = TOKEN) =>
  app.request(GRAPH_UPLOAD_PATH, { method: "POST", body: JSON.stringify(body), headers: { authorization: `Bearer ${token}`, "content-type": "application/json" } });

describe("GET /v1/propagation", () => {
  it("serves the diffusion baseline with upstream delays (spec shape)", async () => {
    const { app } = setup({ statuses: live({ metroFukutoshin: { kind: "delayed", delayMinutes: 25 } }) });
    const res = await app.request("/v1/propagation?line=tokyuToyoko");
    expect(res.status).toBe(200);
    expect(res.headers.get("cache-control")).toBe("public, max-age=60");
    const body = (await res.json()) as PropagationResponse;
    expect(Object.keys(body).sort()).toEqual(["generatedAt", "horizons", "line", "modelVersion", "source", "upstream"]);
    expect(body.line).toBe("tokyuToyoko");
    expect(body.source).toBe("diffusion");
    expect(body.modelVersion).toBe(DIFFUSION_VERSION);
    expect(body.generatedAt).toBe(NOW.toISOString());
    expect(body.horizons.map((h) => h.min)).toEqual([15, 30, 60]);
    for (const h of body.horizons) expect(h.p >= 0.03 && h.p <= 1).toBe(true);
    expect(body.horizons[1]!.p).toBeGreaterThan(0.2);
    expect(body.upstream[0]).toEqual({ line: "metroFukutoshin", delayMin: 25, via: "shibuya" });
  });

  it("treats a stale status (> 10 min old) as unknown", async () => {
    const { app } = setup({ statuses: live({ metroFukutoshin: { kind: "delayed", delayMinutes: 25 } }, "2026-12-18T06:40:00Z") });
    const body = (await (await app.request("/v1/propagation?line=tokyuToyoko")).json()) as PropagationResponse;
    expect(body.upstream).toEqual([]);
    expect(body.horizons.every((h) => h.p === 0.03)).toBe(true);
  });

  it("400 without a line, 404 for an unknown line", async () => {
    const { app } = setup();
    expect((await app.request("/v1/propagation")).status).toBe(400);
    const res = await app.request("/v1/propagation?line=narnia");
    expect(res.status).toBe(404);
    expect(await res.json()).toEqual({ error: "unsupported_line" });
  });

  it("503 (never a crash) when the status source fails", async () => {
    const kv = new MemoryKeyValueStore();
    const service = new PropagationService({ kv, history: null, statuses: async () => { throw new Error("down"); }, now: () => NOW });
    const app = createApp({ aggregator: { getAll: async () => ({ generatedAt: "", lines: [] }), get: async () => live({})[0]! }, store: new InMemoryDeviceStore() });
    registerGraphRoutes(app, { service, history: null, adminToken: null, now: () => NOW, logger: { error: () => {} } });
    expect((await app.request("/v1/propagation?line=yamanote")).status).toBe(503);
  });
});

describe("weights upload and the gate", () => {
  it("guards the admin routes", async () => {
    expect((await post(setup({ token: null }).app, upload())).status).toBe(404);
    expect((await post(setup().app, upload(), "wrong")).status).toBe(401);
    expect((await setup().app.request("/v1/admin/history-export/positions", { headers: { authorization: "Bearer nope" } })).status).toBe(401);
  });

  it("rejects malformed weights and weights for another network", async () => {
    const { app } = setup();
    const bad = persistenceWeights(net);
    bad.networkHash = "0000000000000000";
    const res = await post(app, upload(bad));
    expect(res.status).toBe(400);
    const body = (await res.json()) as { issues: string[] };
    expect(body.issues.join(" ")).toMatch(/networkHash/);
    const short = persistenceWeights(net);
    short.lineBias.pop();
    expect((await post(app, upload(short))).status).toBe(400);
    expect((await post(app, { ...upload(), trainedThrough: "2027-06-01T00:00:00Z" })).status).toBe(400);
    expect((await app.request(GRAPH_UPLOAD_PATH, { method: "POST", body: "{", headers: { authorization: `Bearer ${TOKEN}` } })).status).toBe(400);
  });

  it("stores but does not serve a model without history to backtest on", async () => {
    const { app, kv } = setup();
    const res = await post(app, upload());
    expect(res.status).toBe(200);
    const body = (await res.json()) as { served: boolean; gate: { reason: string }; parameters: number };
    expect(body.served).toBe(false);
    expect(body.gate.reason).toMatch(/no history/);
    expect(body.parameters).toBe(8 * 5 + 8 + 8 * 8 + 8 + 48 * 13 + 48 * 16 + 96 + 3 * 35 + 3 + 49 * 3);
    expect(((await kv.get(GRAPH_KV_KEY)) as StoredGraphModel).modelVersion).toBe("stgnn-v1-2026-12-18");
    const p = (await (await app.request("/v1/propagation?line=yamanote")).json()) as PropagationResponse;
    expect(p.source).toBe("diffusion");
  });

  it("serves the GNN once it beats the baseline on the server's own history, and keeps it across restarts", async () => {
    const history = new MemoryHistoryStore({ capacity: 400_000 });
    const start = Date.parse("2026-12-01T00:00:00Z");
    const bins = Math.floor((NOW.getTime() - start) / (15 * 60_000));
    await history.appendLines(blockHistory(LINES, start, bins));
    const { app, kv } = setup({ history, statuses: live({ yamanote: { kind: "delayed", delayMinutes: 40 } }) });
    const res = await post(app, upload(persistenceWeights(net), "2026-12-12T00:00:00.000Z"));
    expect(res.status).toBe(200);
    const body = (await res.json()) as { served: boolean; gate: { useModel: boolean; origins: number; reason: string; horizons: { brierModel: number; brierBaseline: number }[] } };
    expect(body.gate.reason).toMatch(/Brier below the baseline/);
    expect(body.served).toBe(true);
    expect(body.gate.origins).toBeGreaterThanOrEqual(72);
    const p = (await (await app.request("/v1/propagation?line=yamanote")).json()) as PropagationResponse;
    expect(p.source).toBe("gnn");
    expect(p.modelVersion).toBe("stgnn-v1-2026-12-18");
    // Live delay of 40 min (> 13.5) -> the hand-made weights say it lasts past 60 min.
    expect(p.horizons.map((h) => h.p)).toEqual([1, 1, 1]);
    const summary = (await (await app.request(GRAPH_UPLOAD_PATH, { headers: { authorization: `Bearer ${TOKEN}` } })).json()) as { model: { served: boolean } };
    expect(summary.model.served).toBe(true);

    const again = new PropagationService({ kv, history, statuses: async () => live({}), now: () => NOW });
    await again.init();
    expect(again.served()).toBe(true);
  });
});

describe("GET /v1/admin/history-export/positions", () => {
  it("bins positions per line, catalog station and 15 minutes", async () => {
    const history = new MemoryHistoryStore();
    const at = (m: number) => new Date(Date.parse("2026-12-18T06:00:00Z") + m * 60_000).toISOString();
    await history.appendPositions([
      { observedAt: at(1), line: "metroGinza", source: "odpt", trainId: "A1", direction: "down", fromStation: "odpt.Station:TokyoMetro.Ginza.Shibuya", toStation: null, delayMinutes: 2 },
      { observedAt: at(5), line: "metroGinza", source: "odpt", trainId: "A3", direction: "down", fromStation: "odpt.Station:TokyoMetro.Ginza.Shibuya", toStation: "odpt.Station:TokyoMetro.Ginza.Omotesando", delayMinutes: 6 },
      { observedAt: at(7), line: "metroGinza", source: "odpt", trainId: "A5", direction: "up", fromStation: "odpt.Station:TokyoMetro.Ginza.Nowhere", toStation: null, delayMinutes: null },
      { observedAt: at(20), line: "yamanote", source: "odpt", trainId: "1234G", direction: "up", fromStation: "JR-East.Yamanote.TakanawaGateway", toStation: null, delayMinutes: 1 },
    ]);
    const { app } = setup({ history });
    const res = await app.request("/v1/admin/history-export/positions?days=1&to=2026-12-18T07:00:00Z", { headers: { authorization: `Bearer ${TOKEN}` } });
    expect(res.status).toBe(200);
    expect(res.headers.get("content-type")).toMatch(/text\/csv/);
    expect((await res.text()).trim().split("\n")).toEqual([
      "line,t,station,maxDelayMin,trains",
      "metroGinza,2026-12-18T06:00Z,,,1",
      "metroGinza,2026-12-18T06:00Z,shibuya,6,2",
      "yamanote,2026-12-18T06:15Z,takanawa-gateway,1,1",
    ]);
    expect((await app.request("/v1/admin/history-export/positions?days=99", { headers: { authorization: `Bearer ${TOKEN}` } })).status).toBe(400);
  });
});
