import type { KeyValueStore } from "../history/kv.js";
import type { HistoryReader } from "../ml/types.js";
import { JmaWarningsClient } from "./jma.js";
import { P2PQuakeClient } from "./quake.js";
import { RiskService } from "./service.js";
import { RiskWeatherClient } from "./weather.js";

export { registerRiskRoutes } from "./routes.js";
export { RiskService } from "./service.js";

/**
 * Production wiring (server.ts): live JMA warnings, P2P quakes and Open-Meteo (JMA model) forecasts, model
 * and ACI state in the KV store, a background fit when the stored one is older than 20 h (checked at start and every 6 h), conformal tracking every 15 min.
 * Env: OPEN_METEO_API_KEY (optional, commercial Open-Meteo host). Returns a stop function.
 */
export function startRisk(opts: {
  history: Pick<HistoryReader, "iterate" | "queryLines"> | null;
  kv: KeyValueStore | null;
  trainDays: number;
  env?: NodeJS.ProcessEnv;
  logger?: Pick<Console, "log" | "warn">;
}): { risk: RiskService; stop: () => void } {
  const env = opts.env ?? process.env;
  const logger = opts.logger ?? console;
  const risk = new RiskService({
    warnings: new JmaWarningsClient(fetch, { logger }),
    quakes: new P2PQuakeClient(fetch, { logger }),
    weather: new RiskWeatherClient(fetch, { apiKey: env.OPEN_METEO_API_KEY?.trim() || null, logger }),
    history: opts.history,
    kv: opts.kv,
    now: () => new Date(),
    logger,
  });
  const fit = () => void risk.refitIfStale(opts.trainDays).catch((err) => logger.warn(`[risk] fit failed: ${(err as Error)?.message ?? err}`));
  const track = () => void risk.track().catch((err) => logger.warn(`[risk] tracking failed: ${(err as Error)?.message ?? err}`));
  void risk.init();
  const first = setTimeout(fit, 90_000);
  const daily = setInterval(fit, 6 * 3_600_000);
  const tracker = setInterval(track, 15 * 60_000);
  for (const t of [first, daily, tracker]) t.unref();
  return {
    risk,
    stop: () => {
      clearTimeout(first);
      clearInterval(daily);
      clearInterval(tracker);
    },
  };
}
