import { serve } from "@hono/node-server";
import { anthropicClient } from "./ai/llm.js";
import { CrowdService, DisruptionService } from "./ai/service.js";
import { KvModelArtifactStore } from "./ml/artifact.js";
import { DelayDistributionService } from "./ml/distributionService.js";
import { FoundationForecastService } from "./ml/foundation/service.js"; // Wave 2 (forecast)
import { DelayPredictor } from "./ml/predictor.js";
import { retrain } from "./ml/train.js";
import { OpenMeteoForecastClient } from "./ml/weatherForecast.js";
import { createApp } from "./app.js";
import { loadConfig } from "./config.js";
import { HistoryRecorder } from "./history/recorder.js";
import { openHistoryStorage } from "./history/setup.js";
import { isTrainDelaySource } from "./providers/types.js";
import { PushScheduler } from "./push/scheduler.js";
import { ReportService } from "./reports/service.js";
import { OpenMeteoClient } from "./weather/openMeteo.js";
import { buildAggregator, buildPusher } from "./services.js";
import { InMemoryDeviceStore } from "./store/devices.js";
// Wave 2 (seats)
import { OdptSeatSource, SeatService, SeatStats } from "./seats/index.js";
import { LastTrainService } from "./lasttrain/service.js"; // Wave 2 (evening)

const cfg = loadConfig();
const aggregator = buildAggregator(cfg);
const store = new InMemoryDeviceStore();
const pusher = buildPusher(cfg);
const scheduler = new PushScheduler(store, aggregator, pusher, { intervalMs: cfg.pushIntervalMs });

// Delay history + crowd reports. Optional: without DATABASE_URL they live in memory.
const storage = await openHistoryStorage({ databaseUrl: cfg.databaseUrl, historyFile: cfg.historyFile });
// Assigned below, once the predictor and the analyst exist; the recorder's onPass only runs after start().
let distributions: DelayDistributionService | null = null;
const recorder = new HistoryRecorder(storage.history, aggregator, {
  intervalMs: cfg.historyIntervalMs,
  heartbeatMs: cfg.historyLineHeartbeatMs,
  weather: new OpenMeteoClient(),
  trainSources: aggregator.providers.filter(isTrainDelaySource),
  // Conformal tracking resolves due self-forecasts against the fresh history after every pass.
  onPass: () => distributions?.track(),
});
const reports = new ReportService(storage.reports);

// Delay prediction: latest artifact from kv_store (Postgres) or memory; the heuristic prior until one passes the gate.
const artifacts = new KvModelArtifactStore(storage.kv);
const predictor = new DelayPredictor({ history: storage.history, weather: new OpenMeteoForecastClient(), artifacts, now: () => new Date(), logger: console });
await predictor.reload();
// Disruption analyst: Claude only with ANTHROPIC_API_KEY, rule-based otherwise. Crowd fusion over reports.
const disruptions = new DisruptionService({
  aggregator,
  history: storage.history,
  predictor,
  llm: cfg.anthropicApiKey ? anthropicClient(cfg.anthropicApiKey) : null,
  model: cfg.anthropicModel,
  maxCallsPerHour: cfg.aiMaxCallsPerHour,
  logger: console,
});
// Delay distributions for all 49 lines (ordinal model / empirical prior, conformal upper tail, live conditioning).
distributions = new DelayDistributionService({
  predictor,
  history: storage.history,
  aggregator,
  kv: storage.kv,
  now: () => new Date(),
  persistence: (line, elapsedMin, deltaMin) => disruptions.persistence(line, elapsedMin, deltaMin),
  logger: console,
});
// Wave 2 (forecast): foundation-model forecasts for commuter lines, posted nightly by .github/workflows/foundation-forecast.yml.
const foundation = new FoundationForecastService({ kv: storage.kv, history: storage.history, prior: () => distributions!.empiricalPrior(), now: () => new Date(), logger: console });
distributions.foundation = foundation;
void foundation.init();
// The empirical prior is rebuilt in the background (it streams up to 8 weeks of history); the base shape serves meanwhile.
void distributions.init();
const crowd = new CrowdService({ reports: storage.reports, history: storage.history, kv: storage.kv, aggregator, predictor });
const nightly = async (opts: { days?: number }) => {
  const result = await retrain({ history: storage.history, artifacts, now: () => new Date(), logger: console }, { days: opts.days ?? cfg.mlTrainDays });
  const reputation = await crowd.updateReputation().catch((err) => ({ error: (err as Error)?.message ?? String(err) }));
  void disruptions.ensureIndex(true);
  void distributions?.refreshPrior(true);
  return { ...result, reputation };
};

// Wave 2 (seats): ODPT survey + facility data (keyed, then public centre), rider stats in kv_store.
const seats = new SeatService({ source: new OdptSeatSource({ consumerKey: cfg.odptConsumerKey, logger: console }), stats: new SeatStats(storage.kv) });

const app = createApp({
  aggregator,
  store,
  supportEmail: cfg.supportEmail,
  history: {
    store: storage.history,
    recorder,
    reports: storage.reports,
    exportToken: cfg.historyExportToken,
    cronToken: cfg.cronToken,
  },
  reports,
  forecast: { predictor, retrain: nightly, adminToken: cfg.adminToken, distributions, foundation: { service: foundation, history: storage.history } }, // Wave 2 (forecast): foundation
  ai: { disruptions, crowd },
  seats, // Wave 2 (seats)
  // Wave 2 (evening): last train tonight from ODPT timetables, adjusted for live delays.
  lastTrain: new LastTrainService({ consumerKey: cfg.odptConsumerKey, statuses: async () => (await aggregator.getAll()).lines }),
});
// Wave 2 (risk): GET /v1/risk/:line (weather and quake suspension risk), fit + conformal tracking in the background.
const { registerRiskRoutes, startRisk } = await import("./risk/index.js");
registerRiskRoutes(app, { risk: startRisk({ history: storage.history, kv: storage.kv, trainDays: cfg.mlTrainDays }).risk, now: () => new Date(), adminToken: cfg.adminToken });

// Wave 2 (positions): ODPT train positions → train_positions, GET /v1/positions/:line, early trouble detection
// (GET /v1/anomalies/:line, silent push). POSITIONS_INTERVAL_MS=0 stops polling (positions are then fetched on demand).
const { buildPositions } = await import("./services.js");
const { registerPositionRoutes } = await import("./positions/routes.js");
const { positions, anomalies } = buildPositions(cfg, { aggregator, reports: storage.reports, kv: storage.kv, scheduler });
recorder.addPositionSource(positions);
const { ShinkansenPositionService } = await import("./positions/shinkansen.js");
const centralTrains = aggregator.providers.filter(isTrainDelaySource).find((p) => p.name === "jrcentral");
const shinkansenPositions = centralTrains ? new ShinkansenPositionService({ refresh: () => aggregator.getAll(), source: centralTrains }) : null;
registerPositionRoutes(app, { positions, anomalies, shinkansen: shinkansenPositions });
void anomalies.init().then(() => positions.start());

// Wave 3 (graph): delay propagation across the Tokyo network, GET /v1/propagation (diffusion baseline until a GNN
// trained by .github/workflows/graph-train.yml passes the backtest gate) and its admin export/upload routes.
const { PropagationService } = await import("./ml/graph/service.js");
const { registerGraphRoutes } = await import("./ml/graph/routes.js");
const { probAtLeast } = await import("./ml/distribution.js");
const propagation = new PropagationService({ kv: storage.kv, history: storage.history, statuses: async () => (await aggregator.getAll()).lines, prior: (line, at) => probAtLeast(distributions!.empiricalPrior().distribution(line, at), 10), now: () => new Date(), logger: console });
registerGraphRoutes(app, { service: propagation, history: storage.history, adminToken: cfg.adminToken, now: () => new Date() });
void propagation.init();
// Wave 3 (report): GET /v1/fares (JR fare-band table + ODPT odpt:RailwayFare) for the 定期 advisor.
const { FaresService, registerFareRoutes } = await import("./fares/index.js");
registerFareRoutes(app, { fares: new FaresService({ consumerKey: cfg.odptConsumerKey }) });

const server = serve({ fetch: app.fetch, port: cfg.port, hostname: "0.0.0.0" }, (info) => {
  console.log(
    `Shinkansleep backend on :${info.port} — pusher=${pusher.name}, odpt=${cfg.odptConsumerKey ? "on" : "off"}, mock=${cfg.mockStatus ? "on" : "off"}, ` +
      `history=${storage.history.kind} every ${cfg.historyIntervalMs / 1000}s, export=${cfg.historyExportToken ? "on" : "off"}, cron=${cfg.cronToken ? "on" : "off"}, ` +
      `model=${predictor.serving()?.version ?? "prior"}, analyst=${cfg.anthropicApiKey ? cfg.anthropicModel : "rules"}, admin=${cfg.adminToken ? "on" : "off"}`,
  );
});
scheduler.start();
recorder.start();

function shutdown(sig: string) {
  console.log(`${sig} received, shutting down`);
  scheduler.stop();
  recorder.stop();
  pusher.close?.();
  void storage.close().catch(() => {});
  server.close(() => process.exit(0));
  setTimeout(() => process.exit(0), 5_000).unref();
}
process.on("SIGINT", () => shutdown("SIGINT"));
process.on("SIGTERM", () => shutdown("SIGTERM"));
