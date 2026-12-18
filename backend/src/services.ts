import { StatusAggregator } from "./aggregator.js";
import { AnomalyService } from "./anomaly/service.js";
import type { KeyValueStore } from "./history/kv.js";
import { PositionService, positionsConfig } from "./positions/service.js";
import type { PushScheduler } from "./push/scheduler.js";
import type { ReportStore } from "./reports/store.js";
import type { Config } from "./config.js";
import { JrCentralProvider } from "./providers/jrcentral.js";
import { JrEastProvider } from "./providers/jreast.js";
import { JrEastKantoProvider } from "./providers/jreastKanto.js";
import { JrHokkaidoProvider } from "./providers/jrhokkaido.js";
import { JrKyushuProvider } from "./providers/jrkyushu.js";
import { JrWestProvider } from "./providers/jrwest.js";
import { MockProvider } from "./providers/mock.js";
import { OdptProvider } from "./providers/odpt.js";
import { PrivateRailProvider } from "./providers/privateRail.js";
import type { StatusProvider } from "./providers/types.js";
import { ApnsPusher } from "./push/apns.js";
import { DryRunPusher } from "./push/dryrun.js";
import type { Pusher } from "./push/types.js";

/**
 * Providers in priority order. The operator that runs a line comes first for it:
 * JR West (Sanyō, Hokuriku west) before JR Central (Tōkaidō; also sees Sanyō/Kyūshū trains),
 * JR Kyushu (Kyūshū, Nishi-Kyūshū), JR Hokkaido before JR East (which only mirrors Tōhoku for
 * Hokkaido). JR Central sits before JR Kyushu so its "through trains cut short" notice for
 * Kyūshū is not hidden by a plain "normal". See StatusAggregator
 * for how answers are combined.
 */
export function buildProviders(cfg: Config): StatusProvider[] {
  const list: StatusProvider[] = [];
  if (cfg.mockStatus) list.push(new MockProvider(cfg.mockStatus));
  list.push(new JrWestProvider());
  list.push(new JrCentralProvider());
  list.push(new JrKyushuProvider());
  list.push(new JrHokkaidoProvider());
  list.push(new JrEastProvider());
  list.push(new JrEastKantoProvider()); // Tokyo-area JR lines (Yamanote, Keihin-Tōhoku, Saikyō, …)
  list.push(new PrivateRailProvider()); // Tōkyū, Keikyū, Sōtetsu, Minatomirai: not in ODPT, read from their own sites
  if (cfg.odptConsumerKey) list.push(new OdptProvider(cfg.odptConsumerKey));
  list.push(new OdptProvider(null)); // keyless public ODPT: Tokyo subway / private lines it publishes openly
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

// Wave 2 (positions): live train positions from ODPT and the early trouble detector on top of them
// (docs/WAVE2.md section 2). The detector's signals wake devices through the push scheduler.
export function buildPositions(
  cfg: Pick<Config, "odptConsumerKey">,
  deps: { aggregator: Pick<StatusAggregator, "getAll">; reports: ReportStore | null; kv: KeyValueStore | null; scheduler: Pick<PushScheduler, "pushSignal"> | null },
  env: NodeJS.ProcessEnv = process.env,
): { positions: PositionService; anomalies: AnomalyService } {
  const anomalies = new AnomalyService({
    aggregator: deps.aggregator,
    reports: deps.reports,
    kv: deps.kv,
    pushSignal: deps.scheduler ? (line, signal) => deps.scheduler!.pushSignal(line, signal) : undefined,
  });
  const positions = new PositionService({
    consumerKey: cfg.odptConsumerKey,
    intervalMs: positionsConfig(env).intervalMs,
    onSnapshot: (snaps) => anomalies.onSnapshots(snaps),
  });
  return { positions, anomalies };
}
