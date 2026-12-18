import type { PositionSource } from "../history/recorder.js";
import type { PositionObservation } from "../history/types.js";
import { type FetchLike, USER_AGENT } from "../providers/types.js";
import type { LineId } from "../types.js";
import { LineGeometry, parseOdptRailways, parseOdptTrains } from "./odpt.js";
import { isPositionLine, operatorOf, POSITION_LINES, POSITION_STATIONS, type PositionLineId, type PositionOperator } from "./stations.js";
import type { LineSnapshot, PositionsResponse, TrackedTrain } from "./types.js";

export const ODPT_KEYED_BASE = "https://api.odpt.org/api/v4/";
export const ODPT_PUBLIC_BASE = "https://api-public.odpt.org/api/v4/";

export interface PositionServiceOptions {
  /** ODPT_CONSUMER_KEY. Without it Tokyo Metro has no feed (its odpt:Train is keyed only). */
  consumerKey: string | null;
  fetchImpl?: FetchLike;
  now?: () => number;
  logger?: Pick<Console, "log" | "warn">;
  /** Poll interval of start() (POSITIONS_INTERVAL_MS, default 60 s, min 20 s; 0 = on demand only). */
  intervalMs?: number;
  /** Responses are served from a feed fetched at most this long ago (default 30 s). */
  maxAgeMs?: number;
  /** Called with every fresh, non-frozen feed fetch (the anomaly detector). Errors are logged. */
  onSnapshot?: (snapshots: LineSnapshot[]) => void | Promise<void>;
  /** Override the endpoints (tests). */
  endpoints?: Partial<Record<PositionOperator, string[]>>;
}

interface Feed {
  operator: PositionOperator;
  lines: PositionLineId[];
  endpoints: string[];
  /** Endpoint index that answered last (tried first next time). */
  preferred: number;
  fetchedAt: number;
  byLine: Map<LineId, TrackedTrain[]>;
  newestDate: number;
  inflight: Promise<boolean> | null;
  railwaysAt: number;
  lastWarnAt: number;
  /** Last snapshot's state per train, for the frozen-feed check and direction memory. */
  states: Map<string, { stateKey: string; dir: 1 | -1 | 0 }>;
  lastChangeAt: number;
}

/** Positions older than this are not served or recorded (the feed is failing). */
const STALE_MS = 10 * 60_000;
/** A feed whose newest dc:date is this old, or where no train changed state for this long, is frozen. */
const FROZEN_MS = 5 * 60_000;
const RAILWAY_REFRESH_MS = 24 * 3_600_000;
const RAILWAY_RETRY_MS = 3_600_000;
const FETCH_TIMEOUT_MS = 10_000;

/**
 * Live train positions from ODPT `odpt:Train` for Tokyo Metro (keyed API), Toei and JR East (public centre,
 * keyed API as fallback), projected onto the iOS catalog lines (docs/WAVE2.md section 2).
 *
 * - `positions(line)` serves GET /v1/positions/:line from a feed at most 30 s old, fetching on demand.
 * - `start()` polls every feed (default every 60 s) and hands fresh snapshots to `onSnapshot` (anomaly detector).
 * - As the recorder's `PositionSource`, `latestPositions()` returns the newest positions with operator station ids.
 *
 * Fail-soft: an unreachable or malformed feed yields no trains, never a thrown request.
 */
export class PositionService implements PositionSource {
  readonly name = "odpt-positions";
  private readonly feeds = new Map<PositionOperator, Feed>();
  private readonly geometry = new Map<PositionLineId, LineGeometry>();
  private readonly fetchImpl: FetchLike;
  private readonly now: () => number;
  private readonly logger: Pick<Console, "log" | "warn">;
  private readonly intervalMs: number;
  private readonly maxAgeMs: number;
  private timer: NodeJS.Timeout | null = null;
  private snapshotChain: Promise<void> = Promise.resolve();

  constructor(private readonly opts: PositionServiceOptions) {
    this.fetchImpl = opts.fetchImpl ?? fetch;
    this.now = opts.now ?? Date.now;
    this.logger = opts.logger ?? console;
    this.intervalMs = opts.intervalMs === 0 ? 0 : Math.max(20_000, opts.intervalMs ?? 60_000);
    this.maxAgeMs = opts.maxAgeMs ?? 30_000;
    const key = opts.consumerKey;
    const defaults: Record<PositionOperator, string[]> = {
      TokyoMetro: key ? [ODPT_KEYED_BASE] : [],
      Toei: [ODPT_PUBLIC_BASE, ...(key ? [ODPT_KEYED_BASE] : [])],
      "JR-East": [ODPT_PUBLIC_BASE, ...(key ? [ODPT_KEYED_BASE] : [])],
    };
    for (const line of POSITION_LINES) {
      const op = operatorOf(line);
      const endpoints = opts.endpoints?.[op] ?? defaults[op];
      if (!endpoints.length) continue;
      let feed = this.feeds.get(op);
      if (!feed) {
        feed = {
          operator: op, lines: [], endpoints, preferred: 0, fetchedAt: 0, byLine: new Map(), newestDate: 0, inflight: null,
          railwaysAt: 0, lastWarnAt: 0, states: new Map(), lastChangeAt: 0,
        };
        this.feeds.set(op, feed);
      }
      feed.lines.push(line);
      this.geometry.set(line, new LineGeometry(line));
    }
  }

  /** True when the line has a configured position feed. */
  supports(line: string): line is PositionLineId {
    return isPositionLine(line) && this.feeds.has(operatorOf(line));
  }

  /** Lines with a configured feed. */
  lines(): PositionLineId[] {
    return [...this.feeds.values()].flatMap((f) => f.lines);
  }

  start(): void {
    if (this.timer || this.intervalMs === 0) return;
    void this.refreshAll();
    this.timer = setInterval(() => void this.refreshAll(), this.intervalMs);
    this.timer.unref?.();
  }

  stop(): void {
    if (this.timer) clearInterval(this.timer);
    this.timer = null;
  }

  /** Fetch every feed now (the poll loop) and wait for the detector to see the snapshots. Never throws. */
  async refreshAll(): Promise<void> {
    await Promise.all([...this.feeds.values()].map((f) => this.refresh(f)));
    await this.snapshotChain;
  }

  /** GET /v1/positions/:line. Null when the line has no feed. */
  async positions(line: string): Promise<PositionsResponse | null> {
    if (!this.supports(line)) return null;
    const feed = this.feeds.get(operatorOf(line))!;
    const now = this.now();
    if (now - feed.fetchedAt > this.maxAgeMs) await this.refresh(feed);
    const fresh = this.now() - feed.fetchedAt <= STALE_MS;
    const trains = fresh ? (feed.byLine.get(line) ?? []) : [];
    const newest = trains.reduce((m, t) => Math.max(m, Date.parse(t.position.observedAt)), 0);
    return {
      line,
      observedAt: new Date(newest || (fresh ? feed.fetchedAt : this.now())).toISOString(),
      source: "odpt",
      trains: trains.map((t) => t.position),
      stations: [...POSITION_STATIONS[line]],
    };
  }

  /**
   * PositionSource for the history recorder: the newest positions with operator station ids (`train_positions`).
   * `direction` follows the history convention: "down" = ascending along the catalog order (away from Tokyo on
   * the JR lines, whose catalog order starts at the Tokyo end), "up" = descending.
   */
  latestPositions(): Omit<PositionObservation, "observedAt">[] {
    const out: Omit<PositionObservation, "observedAt">[] = [];
    const now = this.now();
    for (const feed of this.feeds.values()) {
      if (now - feed.fetchedAt > 2 * 60_000) continue;
      for (const [line, trains] of feed.byLine) {
        for (const t of trains) {
          const [from, to] = t.stateKey.split("|");
          out.push({
            line,
            source: "odpt",
            trainId: t.position.trainNumber,
            direction: t.dir === 1 ? "down" : t.dir === -1 ? "up" : "unknown",
            fromStation: from || null,
            toStation: to || null,
            delayMinutes: t.position.delaySec === null ? null : Math.round(t.position.delaySec / 60),
          });
        }
      }
    }
    return out;
  }

  private refresh(feed: Feed): Promise<boolean> {
    if (!feed.inflight) {
      feed.inflight = this.fetchFeed(feed).finally(() => {
        feed.inflight = null;
      });
    }
    return feed.inflight;
  }

  private async getJson(feed: Feed, base: string, type: string): Promise<unknown> {
    const u = new URL(`${base}${type}`);
    u.searchParams.set("odpt:operator", `odpt.Operator:${feed.operator}`);
    if (base === ODPT_KEYED_BASE && this.opts.consumerKey) u.searchParams.set("acl:consumerKey", this.opts.consumerKey);
    const res = await this.fetchImpl(u.toString(), {
      headers: { "User-Agent": USER_AGENT, Accept: "application/json" },
      signal: AbortSignal.timeout(FETCH_TIMEOUT_MS),
    });
    if (!res.ok) throw new Error(`HTTP ${res.status}`);
    return res.json();
  }

  /** Try the endpoints in order (last good one first); the first well-formed array wins. */
  private async fetchFromEndpoints<T>(feed: Feed, type: string, parse: (body: unknown) => T): Promise<T> {
    const order = feed.endpoints.map((_, i) => (i + feed.preferred) % feed.endpoints.length);
    const errors: string[] = [];
    for (const i of order) {
      try {
        const parsed = parse(await this.getJson(feed, feed.endpoints[i]!, type));
        feed.preferred = i;
        return parsed;
      } catch (err) {
        errors.push(`${new URL(feed.endpoints[i]!).host}: ${(err as Error)?.message ?? err}`);
      }
    }
    throw new Error(errors.join("; ") || "no endpoint");
  }

  private async loadRailways(feed: Feed, now: number): Promise<void> {
    if (now - feed.railwaysAt < (this.hasRailways(feed) ? RAILWAY_REFRESH_MS : RAILWAY_RETRY_MS)) return;
    feed.railwaysAt = now;
    try {
      const railways = await this.fetchFromEndpoints(feed, "odpt:Railway", parseOdptRailways);
      for (const r of railways) this.geometry.get(r.line)?.addRailway(r);
    } catch (err) {
      this.warn(feed, `railways: ${(err as Error)?.message ?? err}`);
    }
  }

  private hasRailways(feed: Feed): boolean {
    return feed.lines.some((l) => this.geometry.get(l)?.hasRailwayData);
  }

  private async fetchFeed(feed: Feed): Promise<boolean> {
    const now = this.now();
    await this.loadRailways(feed, now);
    let raw;
    try {
      raw = await this.fetchFromEndpoints(feed, "odpt:Train", parseOdptTrains);
    } catch (err) {
      this.warn(feed, `trains: ${(err as Error)?.message ?? err}`);
      return false;
    }
    const t = this.now();
    const byLine = new Map<LineId, TrackedTrain[]>(feed.lines.map((l) => [l, []]));
    const states = new Map<string, { stateKey: string; dir: 1 | -1 | 0 }>();
    let changed = false;
    let newest = 0;
    for (const r of raw) {
      const geom = this.geometry.get(r.line);
      if (!geom) continue;
      const key = `${r.railway}|${r.trainNumber}`;
      if (states.has(key)) continue;
      const prev = feed.states.get(key);
      const tracked = geom.project(r, t, prev?.dir ?? 0);
      if (!tracked) continue;
      if (!prev || prev.stateKey !== tracked.stateKey) changed = true;
      states.set(key, { stateKey: tracked.stateKey, dir: tracked.dir });
      if (Number.isFinite(r.date)) newest = Math.max(newest, r.date);
      byLine.get(r.line)?.push(tracked);
    }
    if (changed || feed.states.size !== states.size) feed.lastChangeAt = t;
    feed.states = states;
    feed.byLine = byLine;
    feed.fetchedAt = t;
    feed.newestDate = newest;

    // A frozen feed shows every train standing still; it must never look like a network-wide stall.
    const frozen = states.size >= 10 && (t - newest > FROZEN_MS || t - feed.lastChangeAt > FROZEN_MS);
    if (frozen) this.warn(feed, "feed looks frozen; anomaly detection paused");
    else if (this.opts.onSnapshot) {
      // Serialized and detached: a /v1/positions request never waits for the detector.
      const onSnapshot = this.opts.onSnapshot;
      const snaps = feed.lines.map((line) => ({ line, t, trains: byLine.get(line) ?? [] }));
      this.snapshotChain = this.snapshotChain
        .then(() => onSnapshot(snaps))
        .catch((err) => this.logger.warn(`[positions] onSnapshot: ${(err as Error)?.message ?? err}`));
    }
    return true;
  }

  private warn(feed: Feed, msg: string): void {
    const now = this.now();
    if (now - feed.lastWarnAt < 30 * 60_000) return;
    feed.lastWarnAt = now;
    this.logger.warn(`[positions] ${feed.operator} ${msg}`);
  }
}

/** Positions config from the environment (kept here so config.ts stays untouched). */
export function positionsConfig(env: NodeJS.ProcessEnv = process.env): { intervalMs: number } {
  const v = env.POSITIONS_INTERVAL_MS?.trim();
  const n = v === undefined || v === "" ? 60_000 : Number(v);
  return { intervalMs: Number.isFinite(n) && n >= 0 ? n : 60_000 };
}
