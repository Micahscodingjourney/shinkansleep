import { appendFile, mkdir, readFile } from "node:fs/promises";
import { dirname } from "node:path";
import type { LineId } from "../types.js";
import type {
  HistoryQuery,
  HistoryRecord,
  HistoryRecordType,
  LineObservation,
  NoticeObservation,
  PositionObservation,
  TimeRange,
  TrainObservation,
  WeatherObservation,
} from "./types.js";

export * from "./types.js";

/**
 * Append-only storage for the delay history.
 *
 * Implementations: `PostgresHistoryStore` (DATABASE_URL; durable) and `MemoryHistoryStore`
 * (bounded ring buffer, optionally persisted to a JSONL file via HISTORY_FILE).
 *
 * All query methods return rows ordered by `observedAt` ascending, `from` inclusive, `to`
 * exclusive. Methods may throw on storage errors; callers (recorder, HTTP routes) catch.
 */
export interface HistoryStore {
  /** "postgres" | "memory" | "file" — shown in logs and /v1/history responses. */
  readonly kind: string;
  /** Create tables / load the file. Idempotent. */
  init(): Promise<void>;

  appendLines(rows: LineObservation[]): Promise<void>;
  appendTrains(rows: TrainObservation[]): Promise<void>;
  appendWeather(rows: WeatherObservation[]): Promise<void>;
  appendNotices(rows: NoticeObservation[]): Promise<void>;

  queryLines(q: HistoryQuery): Promise<LineObservation[]>;
  queryTrains(q: HistoryQuery): Promise<TrainObservation[]>;
  /** `line` filter matches locations whose `lines` include it. */
  queryWeather(q: HistoryQuery): Promise<WeatherObservation[]>;
  queryNotices(q: HistoryQuery): Promise<NoticeObservation[]>;

  /** Most recent stored line observation per line (used to resume dedupe after a restart). */
  latestLines(): Promise<LineObservation[]>;

  /**
   * Wave 2 hook: train positions (table `train_positions`). Optional so older/fake stores still type-check;
   * both built-in stores implement it. Not part of `iterate` / the NDJSON export yet.
   */
  appendPositions?(rows: PositionObservation[]): Promise<void>;
  queryPositions?(q: HistoryQuery): Promise<PositionObservation[]>;

  /**
   * Stream every row in the range for training jobs and the NDJSON export, without loading it all
   * into memory. Yields all lines, then trains, then weather, then notices (each in time order).
   * `types` restricts which tables are read.
   */
  iterate(range: TimeRange, opts?: { types?: HistoryRecordType[]; batchSize?: number }): AsyncIterable<HistoryRecord>;

  close(): Promise<void>;
}

export const ALL_RECORD_TYPES: HistoryRecordType[] = ["line", "train", "weather", "notice"];

/** Fixed-capacity FIFO: when full, the oldest rows are dropped. */
class Ring<T> {
  private items: T[] = [];
  constructor(private readonly capacity: number) {}
  push(rows: T[]): void {
    for (const r of rows) this.items.push(r);
    if (this.items.length > this.capacity) this.items.splice(0, this.items.length - this.capacity);
  }
  all(): readonly T[] {
    return this.items;
  }
}

export interface MemoryHistoryStoreOptions {
  /** Max rows kept per table. Default 50 000 (≈ a week of 5-min passes for lines). */
  capacity?: number;
  /** JSONL file to append to and reload on init (HISTORY_FILE). Without it, memory only. */
  file?: string | null;
  logger?: Pick<Console, "warn">;
}

type FileLine = { t: HistoryRecordType } & Record<string, unknown>;

/**
 * In-memory history with a bounded ring buffer per table; for dev, tests and as the fallback
 * when no database is configured. With `file`, every append is also written as one JSON line
 * (`{"t":"line",...row}`) and the file is reloaded on `init()` (keeping the newest `capacity`
 * rows per table). The file grows without bound; rotate it yourself if you keep it long.
 */
export class MemoryHistoryStore implements HistoryStore {
  readonly kind: string;
  private readonly lines: Ring<LineObservation>;
  private readonly trains: Ring<TrainObservation>;
  private readonly weather: Ring<WeatherObservation>;
  private readonly notices: Ring<NoticeObservation>;
  private readonly positions: Ring<PositionObservation>;
  private readonly file: string | null;
  private readonly logger: Pick<Console, "warn">;
  private writeChain: Promise<void> = Promise.resolve();

  constructor(opts: MemoryHistoryStoreOptions = {}) {
    const cap = Math.max(1, opts.capacity ?? 50_000);
    this.lines = new Ring(cap);
    this.trains = new Ring(cap);
    this.weather = new Ring(cap);
    this.notices = new Ring(cap);
    this.positions = new Ring(cap);
    this.file = opts.file ?? null;
    this.kind = this.file ? "file" : "memory";
    this.logger = opts.logger ?? console;
  }

  async init(): Promise<void> {
    if (!this.file) return;
    await mkdir(dirname(this.file), { recursive: true });
    let text: string;
    try {
      text = await readFile(this.file, "utf8");
    } catch (err) {
      if ((err as NodeJS.ErrnoException).code === "ENOENT") return;
      throw err;
    }
    let bad = 0;
    for (const raw of text.split("\n")) {
      if (!raw.trim()) continue;
      try {
        const { t, ...row } = JSON.parse(raw) as FileLine;
        this.ring(t)?.push([row as never]);
      } catch {
        bad++;
      }
    }
    if (bad) this.logger.warn(`[history] skipped ${bad} unreadable lines in ${this.file}`);
  }

  private ring(t: HistoryRecordType): Ring<unknown> | null {
    switch (t) {
      case "line": return this.lines;
      case "train": return this.trains;
      case "weather": return this.weather;
      case "notice": return this.notices;
      default: return null;
    }
  }

  private async persist(t: HistoryRecordType, rows: object[]): Promise<void> {
    if (!this.file || !rows.length) return;
    const text = rows.map((r) => JSON.stringify({ t, ...r })).join("\n") + "\n";
    const file = this.file;
    // Serialize writes so concurrent appends never interleave.
    this.writeChain = this.writeChain.then(() => appendFile(file, text, "utf8"));
    await this.writeChain;
  }

  private async append<T extends object>(t: HistoryRecordType, ring: Ring<T>, rows: T[]): Promise<void> {
    if (!rows.length) return;
    const copies = rows.map((r) => structuredClone(r));
    ring.push(copies);
    await this.persist(t, copies);
  }

  appendLines(rows: LineObservation[]) { return this.append("line", this.lines, rows); }
  appendTrains(rows: TrainObservation[]) { return this.append("train", this.trains, rows); }
  appendWeather(rows: WeatherObservation[]) { return this.append("weather", this.weather, rows); }
  appendNotices(rows: NoticeObservation[]) { return this.append("notice", this.notices, rows); }
  /** Positions stay in memory only (not written to HISTORY_FILE): they are high-volume and wave 2 only. */
  async appendPositions(rows: PositionObservation[]): Promise<void> {
    if (rows.length) this.positions.push(rows.map((r) => structuredClone(r)));
  }

  private select<T extends { observedAt: string }>(
    rows: readonly T[],
    q: { from: Date; to: Date; limit?: number },
    lineMatch: (row: T) => boolean,
  ): T[] {
    const from = q.from.getTime();
    const to = q.to.getTime();
    const out: T[] = [];
    for (const r of sortByTime(rows)) {
      const at = Date.parse(r.observedAt);
      if (at < from || at >= to || !lineMatch(r)) continue;
      out.push(structuredClone(r));
      if (q.limit !== undefined && out.length >= q.limit) break;
    }
    return out;
  }

  async queryLines(q: HistoryQuery) {
    return this.select(this.lines.all(), q, (r) => !q.line || r.line === q.line);
  }
  async queryTrains(q: HistoryQuery) {
    return this.select(this.trains.all(), q, (r) => !q.line || r.line === q.line);
  }
  async queryWeather(q: HistoryQuery) {
    return this.select(this.weather.all(), q, (r) => !q.line || r.lines.includes(q.line));
  }
  async queryNotices(q: HistoryQuery) {
    return this.select(this.notices.all(), q, (r) => !q.line || r.line === q.line);
  }

  async queryPositions(q: HistoryQuery) {
    return this.select(this.positions.all(), q, (r) => !q.line || r.line === q.line);
  }

  async latestLines(): Promise<LineObservation[]> {
    const latest = new Map<LineId, LineObservation>();
    for (const r of sortByTime(this.lines.all())) latest.set(r.line, r);
    return [...latest.values()].map((r) => structuredClone(r));
  }

  async *iterate(range: TimeRange, opts: { types?: HistoryRecordType[] } = {}): AsyncIterable<HistoryRecord> {
    const types = new Set(opts.types ?? ALL_RECORD_TYPES);
    const all = () => true;
    if (types.has("line")) for (const row of this.select(this.lines.all(), range, all)) yield { type: "line", row };
    if (types.has("train")) for (const row of this.select(this.trains.all(), range, all)) yield { type: "train", row };
    if (types.has("weather")) for (const row of this.select(this.weather.all(), range, all)) yield { type: "weather", row };
    if (types.has("notice")) for (const row of this.select(this.notices.all(), range, all)) yield { type: "notice", row };
  }

  async close(): Promise<void> {
    await this.writeChain.catch(() => {});
  }
}

/** Stable sort by observedAt (rows are almost always appended in order, so this is cheap). */
function sortByTime<T extends { observedAt: string }>(rows: readonly T[]): readonly T[] {
  let sorted = true;
  for (let i = 1; i < rows.length; i++) {
    if (rows[i - 1]!.observedAt > rows[i]!.observedAt) {
      sorted = false;
      break;
    }
  }
  return sorted ? rows : [...rows].sort((a, b) => Date.parse(a.observedAt) - Date.parse(b.observedAt));
}
