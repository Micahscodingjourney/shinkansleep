import { StatusAggregator } from "./aggregator.js";
import type { Config } from "./config.js";
import { JrEastProvider } from "./providers/jreast.js";
import { MockProvider } from "./providers/mock.js";
import { OdptProvider } from "./providers/odpt.js";
import type { StatusProvider } from "./providers/types.js";
import { UnsupportedProvider } from "./providers/unsupported.js";
import { ApnsPusher } from "./push/apns.js";
import { DryRunPusher } from "./push/dryrun.js";
import type { Pusher } from "./push/types.js";

/** Providers in priority order: mock > jreast > odpt > unsupported. */
export function buildProviders(cfg: Config): StatusProvider[] {
  const list: StatusProvider[] = [];
  if (cfg.mockStatus) list.push(new MockProvider(cfg.mockStatus));
  list.push(new JrEastProvider());
  if (cfg.odptConsumerKey) list.push(new OdptProvider(cfg.odptConsumerKey));
  list.push(new UnsupportedProvider());
  return list.filter((p) => !cfg.disabledProviders.has(p.name));
}

export function buildAggregator(cfg: Config): StatusAggregator {
  return new StatusAggregator(buildProviders(cfg));
}

/** APNs when configured. A bad key logs an error and falls back to dry-run instead of crashing the server. */
export function buildPusher(cfg: Config, logger: Pick<Console, "error"> = console): Pusher {
  if (!cfg.apns) return new DryRunPusher();
  try {
    return new ApnsPusher(cfg.apns);
  } catch (err) {
    logger.error(`[push] APNs disabled: ${err instanceof Error ? err.message : String(err)}`);
    return new DryRunPusher();
  }
}
