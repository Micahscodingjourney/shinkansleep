import { serve } from "@hono/node-server";
import { createApp } from "./app.js";
import { loadConfig } from "./config.js";
import { PushScheduler } from "./push/scheduler.js";
import { buildAggregator, buildPusher } from "./services.js";
import { InMemoryDeviceStore } from "./store/devices.js";

const cfg = loadConfig();
const aggregator = buildAggregator(cfg);
const store = new InMemoryDeviceStore();
const pusher = buildPusher(cfg);
const scheduler = new PushScheduler(store, aggregator, pusher, { intervalMs: cfg.pushIntervalMs });
const app = createApp({ aggregator, store, supportEmail: cfg.supportEmail });

const server = serve({ fetch: app.fetch, port: cfg.port, hostname: "0.0.0.0" }, (info) => {
  console.log(
    `Shinkansleep backend on :${info.port} — pusher=${pusher.name}, odpt=${cfg.odptConsumerKey ? "on" : "off"}, mock=${cfg.mockStatus ? "on" : "off"}`,
  );
});
scheduler.start();

function shutdown(sig: string) {
  console.log(`${sig} received, shutting down`);
  scheduler.stop();
  pusher.close?.();
  server.close(() => process.exit(0));
  setTimeout(() => process.exit(0), 5_000).unref();
}
process.on("SIGINT", () => shutdown("SIGINT"));
process.on("SIGTERM", () => shutdown("SIGTERM"));
