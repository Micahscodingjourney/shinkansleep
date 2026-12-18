import type { Snapshot } from "../aggregator.js";
import { jstDate } from "../providers/http.js";
import type { TrainDelaySource } from "../providers/types.js";
import type { LineId } from "../types.js";
import type { WeatherSource } from "../weather/openMeteo.js";
import type { HistoryStore } from "./store.js";
import {
  type LineObservation,
  type NoticeObservation,
  normalizeMessage,
  type PositionObservation,
  type TrainObservation,
  type WeatherObservation,
} from "./types.js";

/**
 * Wave 2 hook: a feed of train positions (ODPT odpt:Train, operator location feeds). None is configured in
 * wave 1; the recorder already calls it every pass and stores what it returns.
 */
export interface PositionSource {
  readonly name: string;
  latestPositions(): Promise<Omit<PositionObservation, "observedAt">[]> | Omit<PositionObservation, "observedAt">[];
}

export interface HistoryRecorderOptions {
  /** Pass interval for start(). Default 5 min, min 60 s (HISTORY_INTERVAL_MS). */
  intervalMs?: number;
  /**
   * Re-store an unchanged line status after this long. Default 0: every pass stores all 49 lines
   * (docs/WAVE1.md section 4 H), so each pass is a complete snapshot of the network. Set
   * HISTORY_LINE_HEARTBEAT_MS (e.g. 3600000) to go back to store-on-change plus an hourly heartbeat when
   * database space is tight.
   */
  heartbeatMs?: number;
  /** Re-store an unchanged weather point after this long. Default 60 min. */
  weatherHeartbeatMs?: number;
  /** Re-store an unchanged train delay after this long. Default 30 min. */
  trainHeartbeatMs?: number;
  /** Minimum time between weather fetches (Open-Meteo "current" has 15-min resolution). Default 15 min. */
  weatherIntervalMs?: number;
  /** Ignore train snapshots older than this (provider failing). Default 10 min. */
  maxTrainAgeMs?: number;
  weather?: WeatherSource | null;
  trainSources?: TrainDelaySource[];
  /** Wave 2: train position feeds (empty in wave 1). */
  positionSources?: PositionSource[];
  /** Called after every pass (e.g. the conformal tracker resolves due forecasts). Errors are logged. */
  onPass?: (result: RecordResult) => void | Promise<void>;
  now?: () => Date;
  logger?: Pick<Console, "log" | "warn">;
}

/** What one pass stored (counts of rows written per table). */
export interface RecordResult {
  observedAt: string;
  lines: number;
  trains: number;
  weather: number;
  notices: number;
  positions: number;
  /** Errors are logged and listed here; a pass never throws. */
  errors: string[];
  durationMs: number;
}

interface Seen {
  key: string;
  at: number;
}

const MIN_INTERVAL_MS = 60_000;

/**
 * Background recorder: every `intervalMs` it snapshots the aggregator's line statuses, per-train
 * delays (from TrainDelaySource providers, i.e. JR Central), weather, and operator message texts
 * into a HistoryStore.
 *
 * Lines: by default all 49 lines are stored on every pass (`reason: "change"` when the (kind, delay,
 * source, message with digits collapsed) changed, else `"heartbeat"`). With `heartbeatMs` > 0 an unchanged
 * line is only re-stored after that long (store-on-change, the pre-wave-1 behaviour). Other tables dedupe:
 * a train row when the train is
 * first seen, its delay or line changes, or after `trainHeartbeatMs`; a weather row when Open-Meteo's
 * timestamp for that point changes (or it goes missing/returns); a notice once per distinct text.
 *
 * Fail-safe: every source and every store call is isolated; runOnce() never throws.
 */
export class HistoryRecorder {
  readonly intervalMs: number;
  private readonly heartbeatMs: number;
  private readonly weatherHeartbeatMs: number;
  private readonly trainHeartbeatMs: number;
  private readonly weatherIntervalMs: number;
  private readonly maxTrainAgeMs: number;
  private readonly now: () => Date;
  private readonly logger: Pick<Console, "log" | "warn">;
  private readonly weather: WeatherSource | null;
  private readonly trainSources: TrainDelaySource[];
  private readonly positionSources: PositionSource[];
  // Wave 2 (positions): dedupe of train_positions rows, like trains (change or heartbeat).
  private readonly positionSeen = new Map<string, Seen>();
  private readonly onPass: HistoryRecorderOptions["onPass"];

  private timer: NodeJS.Timeout | null = null;
  private inflight: Promise<RecordResult> | null = null;
  private resumed = false;
  private lastWeatherFetch = 0;
  private readonly lineSeen = new Map<LineId, Seen>();
  private readonly noticeSeen = new Map<string, number>();
  private readonly trainSeen = new Map<string, Seen>();
  private readonly weatherSeen = new Map<string, Seen>();
  /** Most recent completed pass, for /v1/cron/tick and logs. */
  lastResult: RecordResult | null = null;

  constructor(
    private readonly store: HistoryStore,
    private readonly aggregator: { getAll(): Promise<Snapshot> },
    opts: HistoryRecorderOptions = {},
  ) {
    this.intervalMs = Math.max(MIN_INTERVAL_MS, opts.intervalMs ?? 5 * 60_000);
    this.heartbeatMs = Math.max(0, opts.heartbeatMs ?? 0);
    this.weatherHeartbeatMs = opts.weatherHeartbeatMs ?? 60 * 60_000;
    this.trainHeartbeatMs = opts.trainHeartbeatMs ?? 30 * 60_000;
    this.weatherIntervalMs = opts.weatherIntervalMs ?? 15 * 60_000;
    this.maxTrainAgeMs = opts.maxTrainAgeMs ?? 10 * 60_000;
    this.weather = opts.weather ?? null;
    this.trainSources = opts.trainSources ?? [];
    this.positionSources = opts.positionSources ?? [];
    this.onPass = opts.onPass;
    this.now = opts.now ?? (() => new Date());
    this.logger = opts.logger ?? console;
  }

  // Wave 2 (positions): position feeds are built after the recorder in server.ts.
  addPositionSource(src: PositionSource): void {
    this.positionSources.push(src);
  }

  start(): void {
    if (this.timer) return;
    void this.runOnce();
    this.timer = setInterval(() => void this.runOnce(), this.intervalMs);
    this.timer.unref?.();
  }

  stop(): void {
    if (this.timer) clearInterval(this.timer);
    this.timer = null;
  }

  /** One recording pass. Concurrent callers (timer + cron tick) share the same pass. */
  runOnce(): Promise<RecordResult> {
    if (!this.inflight) {
      this.inflight = this.pass().finally(() => {
        this.inflight = null;
      });
    }
    return this.inflight;
  }

  private async pass(): Promise<RecordResult> {
    const started = this.now();
    const observedAt = started.toISOString();
    const t = started.getTime();
    const result: RecordResult = { observedAt, lines: 0, trains: 0, weather: 0, notices: 0, positions: 0, errors: [], durationMs: 0 };
    const attempt = async (label: string, fn: () => Promise<void>) => {
      try {
        await fn();
      } catch (err) {
        const msg = `${label}: ${(err as Error)?.message ?? String(err)}`;
        result.errors.push(msg);
        this.logger.warn(`[history] ${msg}`);
      }
    };

    // After a restart, continue dedupe from what is already stored instead of re-storing everything.
    if (!this.resumed) {
      await attempt("resume", async () => {
        for (const r of await this.store.latestLines()) {
          this.lineSeen.set(r.line, { key: lineKey(r), at: Date.parse(r.observedAt) });
        }
      });
      this.resumed = true;
    }

    // Weather first so its 10 s timeout overlaps with nothing else that matters; it never throws.
    const weatherPromise = this.weather && t - this.lastWeatherFetch >= this.weatherIntervalMs
      ? (this.lastWeatherFetch = t, this.weather.fetchWeather())
      : null;

    let snapshot: Snapshot | null = null;
    await attempt("status", async () => {
      snapshot = await this.aggregator.getAll();
    });

    if (snapshot) {
      const { lines, notices } = this.diffLines(snapshot, observedAt, t);
      await attempt("store lines", async () => {
        await this.store.appendLines(lines);
        result.lines = lines.length;
        for (const r of lines) this.lineSeen.set(r.line, { key: lineKey(r), at: t });
      });
      await attempt("store notices", async () => {
        await this.store.appendNotices(notices);
        result.notices = notices.length;
        for (const n of notices) this.noticeSeen.set(noticeKey(n), t);
      });
    }

    const trains = this.diffTrains(observedAt, t);
    await attempt("store trains", async () => {
      await this.store.appendTrains(trains);
      result.trains = trains.length;
      for (const r of trains) this.trainSeen.set(trainKey(r), { key: trainValue(r), at: t });
    });

    if (weatherPromise) {
      await attempt("weather", async () => {
        const rows = this.diffWeather(await weatherPromise, observedAt, t);
        await this.store.appendWeather(rows);
        result.weather = rows.length;
        for (const r of rows) this.weatherSeen.set(r.location, { key: weatherValue(r), at: t });
      });
    }

    if (this.positionSources.length && this.store.appendPositions) {
      await attempt("store positions", async () => {
        // Wave 2 (positions): a row when a train's position or delay changed since its last stored row, or after
        // trainHeartbeatMs (default 30 min), so a long stall stays visible without re-storing every pass.
        const rows: PositionObservation[] = [];
        const keys: string[] = [];
        const inPass = new Set<string>();
        for (const src of this.positionSources) {
          try {
            for (const p of await src.latestPositions()) {
              const key = `${p.source}|${p.line}|${p.trainId}`;
              const prev = this.positionSeen.get(key);
              if (inPass.has(key) || (prev && prev.key === positionValue(p) && t - prev.at < this.trainHeartbeatMs)) continue;
              rows.push({ ...p, observedAt });
              keys.push(key);
              inPass.add(key);
            }
          } catch (err) {
            result.errors.push(`positions ${src.name}: ${(err as Error)?.message ?? err}`);
          }
        }
        await this.store.appendPositions!(rows);
        result.positions = rows.length;
        rows.forEach((r, i) => this.positionSeen.set(keys[i]!, { key: positionValue(r), at: t }));
      });
    }

    this.prune(t);
    result.durationMs = this.now().getTime() - t;
    this.lastResult = result;
    if (this.onPass) await attempt("onPass", async () => this.onPass!(result));
    return result;
  }

  private diffLines(snapshot: Snapshot, observedAt: string, t: number) {
    const lines: LineObservation[] = [];
    const notices: NoticeObservation[] = [];
    // StatusAggregator returns every line in LINES (a line no provider covers is a synthesized "unknown"),
    // so with the default heartbeatMs = 0 each pass is a complete snapshot of all 49 lines.
    for (const s of snapshot.lines) {
      const row: LineObservation = {
        observedAt,
        line: s.line,
        kind: s.kind,
        delayMinutes: s.delayMinutes === null ? null : Math.round(s.delayMinutes),
        source: s.source,
        message: s.message,
        fetchedAt: s.fetchedAt,
        reason: "change",
      };
      const prev = this.lineSeen.get(s.line);
      if (!prev || prev.key !== lineKey(row)) lines.push(row);
      else if (t - prev.at >= this.heartbeatMs) lines.push({ ...row, reason: "heartbeat" });

      // Operator texts only (not our own "source unavailable" explanations).
      if (s.message && s.kind !== "unknown") {
        const n: NoticeObservation = { observedAt, line: s.line, source: s.source, kind: s.kind, delayMinutes: row.delayMinutes, message: s.message };
        if (!this.noticeSeen.has(noticeKey(n))) notices.push(n);
      }
    }
    return { lines, notices };
  }

  private diffTrains(observedAt: string, t: number): TrainObservation[] {
    const out: TrainObservation[] = [];
    const serviceDate = jstDate(new Date(t));
    const inPass = new Set<string>();
    for (const src of this.trainSources) {
      let snap;
      try {
        snap = src.latestTrains();
      } catch {
        continue;
      }
      if (!snap || t - Date.parse(snap.fetchedAt) > this.maxTrainAgeMs) continue;
      for (const tr of snap.trains) {
        const row: TrainObservation = {
          observedAt,
          serviceDate,
          line: tr.line,
          operator: tr.operator,
          trainType: tr.trainType,
          trainName: tr.trainName,
          trainNumber: tr.trainNumber,
          direction: tr.direction,
          delayMinutes: Math.round(tr.delayMinutes),
          stationId: tr.stationId,
          stationName: tr.stationName,
          position: tr.position,
          reason: "change",
        };
        const key = trainKey(row);
        if (inPass.has(key)) continue;
        inPass.add(key);
        const prev = this.trainSeen.get(key);
        if (!prev || prev.key !== trainValue(row)) out.push(row);
        else if (t - prev.at >= this.trainHeartbeatMs) out.push({ ...row, reason: "heartbeat" });
      }
    }
    return out;
  }

  private diffWeather(rows: WeatherObservation[], observedAt: string, t: number): WeatherObservation[] {
    const out: WeatherObservation[] = [];
    for (const r of rows) {
      const row = { ...r, observedAt, reason: "change" as const };
      const prev = this.weatherSeen.get(r.location);
      if (!prev || prev.key !== weatherValue(row)) out.push(row);
      else if (t - prev.at >= this.weatherHeartbeatMs) out.push({ ...row, reason: "heartbeat" });
    }
    return out;
  }

  /** Bound dedupe memory: trains finish within a day; notices repeat rarely after a day. */
  private prune(t: number): void {
    const day = 24 * 60 * 60_000;
    for (const [k, v] of this.trainSeen) if (t - v.at > 6 * 60 * 60_000) this.trainSeen.delete(k);
    for (const [k, v] of this.positionSeen) if (t - v.at > 6 * 60 * 60_000) this.positionSeen.delete(k); // Wave 2 (positions)
    for (const [k, at] of this.noticeSeen) if (t - at > day) this.noticeSeen.delete(k);
  }
}

function lineKey(r: Pick<LineObservation, "kind" | "delayMinutes" | "source" | "message">): string {
  return `${r.kind}|${r.delayMinutes ?? ""}|${r.source}|${normalizeMessage(r.message)}`;
}
function noticeKey(n: NoticeObservation): string {
  return `${n.line}|${n.source}|${normalizeMessage(n.message)}`;
}
function trainKey(r: TrainObservation): string {
  return `${r.operator}|${r.serviceDate}|${r.direction}|${r.trainType}|${r.trainNumber}`;
}
function trainValue(r: TrainObservation): string {
  return `${r.line}|${r.delayMinutes}`;
}
function positionValue(r: Pick<PositionObservation, "fromStation" | "toStation" | "delayMinutes" | "direction">): string {
  return `${r.fromStation}|${r.toStation}|${r.delayMinutes}|${r.direction}`;
}
function weatherValue(r: WeatherObservation): string {
  return r.missing ? "missing" : (r.weatherTime ?? "");
}
