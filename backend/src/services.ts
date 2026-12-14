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

export function buildPusher(cfg: Config): Pusher {
  return cfg.apns ? new ApnsPusher(cfg.apns) : new DryRunPusher();
}
