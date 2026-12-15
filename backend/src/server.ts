import { serve } from "@hono/node-server";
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

const cfg = loadConfig();
const aggregator = buildAggregator(cfg);
const store = new InMemoryDeviceStore();
const pusher = buildPusher(cfg);
const scheduler = new PushScheduler(store, aggregator, pusher, { intervalMs: cfg.pushIntervalMs });

// Delay history + crowd reports. Optional: without DATABASE_URL they live in memory.
const storage = await openHistoryStorage({ databaseUrl: cfg.databaseUrl, historyFile: cfg.historyFile });
const recorder = new HistoryRecorder(storage.history, aggregator, {
  intervalMs: cfg.historyIntervalMs,
  weather: new OpenMeteoClient(),
  trainSources: aggregator.providers.filter(isTrainDelaySource),
});
const reports = new ReportService(storage.reports);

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
});

const server = serve({ fetch: app.fetch, port: cfg.port, hostname: "0.0.0.0" }, (info) => {
  console.log(
    `Shinkansleep backend on :${info.port} — pusher=${pusher.name}, odpt=${cfg.odptConsumerKey ? "on" : "off"}, mock=${cfg.mockStatus ? "on" : "off"}, ` +
      `history=${storage.history.kind} every ${cfg.historyIntervalMs / 1000}s, export=${cfg.historyExportToken ? "on" : "off"}, cron=${cfg.cronToken ? "on" : "off"}`,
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
