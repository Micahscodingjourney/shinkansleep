import pg from "pg";
import { isLineId, type LineId, type LineStatusKind } from "../types.js";
import { ALL_RECORD_TYPES, type HistoryStore } from "./store.js";
import type {
  HistoryQuery,
  HistoryRecord,
  HistoryRecordType,
  LineObservation,
  NoticeObservation,
  ObservationReason,
  PositionObservation,
  TimeRange,
  TrainDirection,
  TrainObservation,
  WeatherObservation,
} from "./types.js";

/** Minimal surface of pg.Pool we use (lets tests pass a fake). */
export type Queryable = Pick<pg.Pool, "query">;

/**
 * Versioned, idempotent migrations. Never edit an applied entry; append a new one.
 * Applied inside one transaction under an advisory lock, so concurrent boots are safe.
 */
export const MIGRATIONS: { version: number; sql: string }[] = [
  {
    version: 1,
    sql: `
      CREATE TABLE IF NOT EXISTS line_observations (
        id            BIGSERIAL PRIMARY KEY,
        observed_at   TIMESTAMPTZ NOT NULL,
        line          TEXT NOT NULL,
        kind          TEXT NOT NULL,
        delay_minutes INTEGER,
        source        TEXT NOT NULL,
        message       TEXT,
        fetched_at    TIMESTAMPTZ NOT NULL,
        reason        TEXT NOT NULL
      );
      CREATE INDEX IF NOT EXISTS line_observations_line_time ON line_observations (line, observed_at);
      CREATE INDEX IF NOT EXISTS line_observations_time ON line_observations (observed_at);

      CREATE TABLE IF NOT EXISTS train_observations (
        id            BIGSERIAL PRIMARY KEY,
        observed_at   TIMESTAMPTZ NOT NULL,
        service_date  DATE NOT NULL,
        line          TEXT NOT NULL,
        operator      TEXT NOT NULL,
        train_type    TEXT NOT NULL,
        train_name    TEXT,
        train_number  TEXT NOT NULL,
        direction     TEXT NOT NULL,
        delay_minutes INTEGER NOT NULL,
        station_id    TEXT,
        station_name  TEXT,
        position      TEXT,
        reason        TEXT NOT NULL
      );
      CREATE INDEX IF NOT EXISTS train_observations_line_time ON train_observations (line, observed_at);
      CREATE INDEX IF NOT EXISTS train_observations_time ON train_observations (observed_at);
      CREATE INDEX IF NOT EXISTS train_observations_run ON train_observations (service_date, direction, train_type, train_number);

      CREATE TABLE IF NOT EXISTS weather_observations (
        id               BIGSERIAL PRIMARY KEY,
        observed_at      TIMESTAMPTZ NOT NULL,
        location         TEXT NOT NULL,
        latitude         DOUBLE PRECISION NOT NULL,
        longitude        DOUBLE PRECISION NOT NULL,
        lines            TEXT[] NOT NULL,
        weather_time     TIMESTAMPTZ,
        temperature_c    REAL,
        precipitation_mm REAL,
        snowfall_cm      REAL,
        wind_speed_kmh   REAL,
        wind_gusts_kmh   REAL,
        weather_code     INTEGER,
        missing          BOOLEAN NOT NULL,
        reason           TEXT NOT NULL
      );
      CREATE INDEX IF NOT EXISTS weather_observations_time ON weather_observations (observed_at);
      CREATE INDEX IF NOT EXISTS weather_observations_location_time ON weather_observations (location, observed_at);

      CREATE TABLE IF NOT EXISTS notice_observations (
        id            BIGSERIAL PRIMARY KEY,
        observed_at   TIMESTAMPTZ NOT NULL,
        line          TEXT NOT NULL,
        source        TEXT NOT NULL,
        kind          TEXT NOT NULL,
        delay_minutes INTEGER,
        message       TEXT NOT NULL
      );
      CREATE INDEX IF NOT EXISTS notice_observations_line_time ON notice_observations (line, observed_at);
      CREATE INDEX IF NOT EXISTS notice_observations_time ON notice_observations (observed_at);

      CREATE TABLE IF NOT EXISTS crowd_reports (
        id          UUID PRIMARY KEY,
        received_at TIMESTAMPTZ NOT NULL,
        line        TEXT NOT NULL,
        kind        TEXT NOT NULL,
        station     TEXT,
        device_hash TEXT NOT NULL
      );
      CREATE INDEX IF NOT EXISTS crowd_reports_line_time ON crowd_reports (line, received_at);
      CREATE INDEX IF NOT EXISTS crowd_reports_time ON crowd_reports (received_at);
    `,
  },
  {
    // Derived state for backend/src/ml and backend/src/ai: model artifacts, reporter reputation.
    version: 2,
    sql: `
      CREATE TABLE IF NOT EXISTS kv_store (
        key        TEXT PRIMARY KEY,
        value      JSONB NOT NULL,
        updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
      );
    `,
  },
  {
    // Wave 2 hook (docs/WAVE1.md section 4 H): per-train positions. Empty until a PositionSource exists.
    version: 3,
    sql: `
      CREATE TABLE IF NOT EXISTS train_positions (
        id            BIGSERIAL PRIMARY KEY,
        observed_at   TIMESTAMPTZ NOT NULL,
        line          TEXT NOT NULL,
        source        TEXT NOT NULL,
        train_id      TEXT NOT NULL,
        direction     TEXT NOT NULL,
        from_station  TEXT,
        to_station    TEXT,
        delay_minutes INTEGER
      );
      CREATE INDEX IF NOT EXISTS train_positions_line_time ON train_positions (line, observed_at);
      CREATE INDEX IF NOT EXISTS train_positions_time ON train_positions (observed_at);
    `,
  },
  {
    // Supabase serves every table in `public` over its REST API to anyone with the project's anon key.
    // Only this backend may touch the data, so enable row level security with no policies (deny all) and
    // drop the API roles' grants. The backend connects as the tables' owner, which RLS does not restrict.
    // Any later migration that creates a table must do the same (enforced by historyStore.test.ts).
    version: 4,
    sql: `
      ALTER TABLE schema_migrations    ENABLE ROW LEVEL SECURITY;
      ALTER TABLE line_observations    ENABLE ROW LEVEL SECURITY;
      ALTER TABLE train_observations   ENABLE ROW LEVEL SECURITY;
      ALTER TABLE weather_observations ENABLE ROW LEVEL SECURITY;
      ALTER TABLE notice_observations  ENABLE ROW LEVEL SECURITY;
      ALTER TABLE crowd_reports        ENABLE ROW LEVEL SECURITY;
      ALTER TABLE kv_store             ENABLE ROW LEVEL SECURITY;
      ALTER TABLE train_positions      ENABLE ROW LEVEL SECURITY;

      DO $$
      DECLARE api_role TEXT;
      BEGIN
        -- These roles exist on Supabase only; plain Postgres and Neon skip the loop.
        FOR api_role IN SELECT rolname FROM pg_roles WHERE rolname IN ('anon', 'authenticated') LOOP
          EXECUTE format(
            'REVOKE ALL ON schema_migrations, line_observations, train_observations, weather_observations,
               notice_observations, crowd_reports, kv_store, train_positions FROM %I', api_role);
          EXECUTE format(
            'REVOKE ALL ON SEQUENCE line_observations_id_seq, train_observations_id_seq,
               weather_observations_id_seq, notice_observations_id_seq, train_positions_id_seq FROM %I', api_role);
        END LOOP;
      END $$;
    `,
  },
];

const MIGRATION_LOCK_ID = 7_243_118_001; // arbitrary constant for pg_advisory_xact_lock

/** Apply pending migrations. Safe to call on every boot and from several instances at once. */
export async function migrate(pool: pg.Pool): Promise<number[]> {
  const client = await pool.connect();
  const applied: number[] = [];
  try {
    await client.query("BEGIN");
    await client.query("SELECT pg_advisory_xact_lock($1)", [MIGRATION_LOCK_ID]);
    await client.query(
      "CREATE TABLE IF NOT EXISTS schema_migrations (version INTEGER PRIMARY KEY, applied_at TIMESTAMPTZ NOT NULL DEFAULT now())",
    );
    const done = new Set(
      (await client.query<{ version: number }>("SELECT version FROM schema_migrations")).rows.map((r) => Number(r.version)),
    );
    for (const m of MIGRATIONS) {
      if (done.has(m.version)) continue;
      await client.query(m.sql);
      await client.query("INSERT INTO schema_migrations (version) VALUES ($1)", [m.version]);
      applied.push(m.version);
    }
    await client.query("COMMIT");
    return applied;
  } catch (err) {
    await client.query("ROLLBACK").catch(() => {});
    throw err;
  } finally {
    client.release();
  }
}

/** One pool per process. Small: Neon/Supabase free tiers allow few connections. */
export function createPool(connectionString: string, logger: Pick<Console, "error"> = console): pg.Pool {
  const pool = new pg.Pool({
    connectionString,
    max: 4,
    connectionTimeoutMillis: 10_000,
    idleTimeoutMillis: 30_000,
    statement_timeout: 30_000,
  });
  // An idle client error (e.g. the server closed the connection) must not crash the process.
  pool.on("error", (err) => logger.error(`[postgres] idle client error: ${err.message}`));
  return pool;
}

/** Build `($1,$2,…),($n,…)` for a multi-row INSERT. Values are always passed as parameters. */
export function placeholders(rowCount: number, colCount: number): string {
  const groups: string[] = [];
  for (let r = 0; r < rowCount; r++) {
    const cols: string[] = [];
    for (let c = 1; c <= colCount; c++) cols.push(`$${r * colCount + c}`);
    groups.push(`(${cols.join(",")})`);
  }
  return groups.join(",");
}

/** Insert in chunks (Postgres allows at most 65 535 parameters per statement). */
export async function insertRows<T>(db: Queryable, table: string, columns: string[], rows: T[], toValues: (r: T) => unknown[]): Promise<void> {
  const chunk = Math.max(1, Math.floor(10_000 / columns.length));
  for (let i = 0; i < rows.length; i += chunk) {
    const part = rows.slice(i, i + chunk);
    const values = part.flatMap(toValues);
    await db.query(`INSERT INTO ${table} (${columns.join(",")}) VALUES ${placeholders(part.length, columns.length)}`, values);
  }
}

const iso = (v: unknown): string => (v instanceof Date ? v : new Date(String(v))).toISOString();
const isoOrNull = (v: unknown): string | null => (v === null || v === undefined ? null : iso(v));
const num = (v: unknown): number | null => (v === null || v === undefined ? null : Number(v));
const intOrNull = (v: number | null): number | null => (v === null ? null : Math.round(v));
const asLine = (v: unknown): LineId => {
  const s = String(v);
  if (!isLineId(s)) throw new Error(`unexpected line id in database: ${s}`);
  return s;
};
/** DATE columns come back as JS Date at local midnight unless parsed as text; we select them ::text. */
const dateText = (v: unknown): string => String(v).slice(0, 10);

type Row = Record<string, unknown>;

const toLine = (r: Row): LineObservation => ({
  observedAt: iso(r.observed_at),
  line: asLine(r.line),
  kind: String(r.kind) as LineStatusKind,
  delayMinutes: num(r.delay_minutes),
  source: String(r.source),
  message: (r.message as string | null) ?? null,
  fetchedAt: iso(r.fetched_at),
  reason: String(r.reason) as ObservationReason,
});
const toTrain = (r: Row): TrainObservation => ({
  observedAt: iso(r.observed_at),
  serviceDate: dateText(r.service_date),
  line: asLine(r.line),
  operator: String(r.operator),
  trainType: String(r.train_type),
  trainName: (r.train_name as string | null) ?? null,
  trainNumber: String(r.train_number),
  direction: String(r.direction) as TrainDirection,
  delayMinutes: Number(r.delay_minutes),
  stationId: (r.station_id as string | null) ?? null,
  stationName: (r.station_name as string | null) ?? null,
  position: (r.position as "at" | "between" | null) ?? null,
  reason: String(r.reason) as ObservationReason,
});
const toWeather = (r: Row): WeatherObservation => ({
  observedAt: iso(r.observed_at),
  location: String(r.location),
  latitude: Number(r.latitude),
  longitude: Number(r.longitude),
  lines: ((r.lines as string[] | null) ?? []).filter(isLineId),
  weatherTime: isoOrNull(r.weather_time),
  temperatureC: num(r.temperature_c),
  precipitationMm: num(r.precipitation_mm),
  snowfallCm: num(r.snowfall_cm),
  windSpeedKmh: num(r.wind_speed_kmh),
  windGustsKmh: num(r.wind_gusts_kmh),
  weatherCode: num(r.weather_code),
  missing: Boolean(r.missing),
  reason: String(r.reason) as ObservationReason,
});
const toNotice = (r: Row): NoticeObservation => ({
  observedAt: iso(r.observed_at),
  line: asLine(r.line),
  source: String(r.source),
  kind: String(r.kind) as LineStatusKind,
  delayMinutes: num(r.delay_minutes),
  message: String(r.message),
});

const toPosition = (r: Row): PositionObservation => ({
  observedAt: iso(r.observed_at),
  line: asLine(r.line),
  source: String(r.source),
  trainId: String(r.train_id),
  direction: String(r.direction) as TrainDirection,
  fromStation: (r.from_station as string | null) ?? null,
  toStation: (r.to_station as string | null) ?? null,
  delayMinutes: num(r.delay_minutes),
});

interface TableSpec<T> {
  table: string;
  /** SELECT list (DATE columns cast to text). */
  select: string;
  /** WHERE fragment for the line filter, using parameter $3. */
  lineFilter: string;
  map: (r: Row) => T;
}

const LINE_SPEC: TableSpec<LineObservation> = {
  table: "line_observations",
  select: "id, observed_at, line, kind, delay_minutes, source, message, fetched_at, reason",
  lineFilter: "line = $3",
  map: toLine,
};
const TRAIN_SPEC: TableSpec<TrainObservation> = {
  table: "train_observations",
  select:
    "id, observed_at, service_date::text AS service_date, line, operator, train_type, train_name, train_number, direction, delay_minutes, station_id, station_name, position, reason",
  lineFilter: "line = $3",
  map: toTrain,
};
const WEATHER_SPEC: TableSpec<WeatherObservation> = {
  table: "weather_observations",
  select:
    "id, observed_at, location, latitude, longitude, lines, weather_time, temperature_c, precipitation_mm, snowfall_cm, wind_speed_kmh, wind_gusts_kmh, weather_code, missing, reason",
  lineFilter: "$3 = ANY(lines)",
  map: toWeather,
};
const NOTICE_SPEC: TableSpec<NoticeObservation> = {
  table: "notice_observations",
  select: "id, observed_at, line, source, kind, delay_minutes, message",
  lineFilter: "line = $3",
  map: toNotice,
};

const POSITION_SPEC: TableSpec<PositionObservation> = {
  table: "train_positions",
  select: "id, observed_at, line, source, train_id, direction, from_station, to_station, delay_minutes",
  lineFilter: "line = $3",
  map: toPosition,
};

/**
 * Durable history in Postgres (DATABASE_URL). Tables: line_observations, train_observations,
 * weather_observations, notice_observations (+ crowd_reports, used by PostgresReportStore).
 * Every query is parameterized; table/column names are constants.
 */
export class PostgresHistoryStore implements HistoryStore {
  readonly kind = "postgres";
  private readonly ownsPool: boolean;
  readonly pool: pg.Pool;

  constructor(poolOrUrl: pg.Pool | string, private readonly logger: Pick<Console, "log" | "error"> = console) {
    this.ownsPool = typeof poolOrUrl === "string";
    this.pool = typeof poolOrUrl === "string" ? createPool(poolOrUrl, logger) : poolOrUrl;
  }

  async init(): Promise<void> {
    const applied = await migrate(this.pool);
    if (applied.length) this.logger.log(`[postgres] applied migrations ${applied.join(", ")}`);
  }

  async appendLines(rows: LineObservation[]): Promise<void> {
    await insertRows(
      this.pool,
      "line_observations",
      ["observed_at", "line", "kind", "delay_minutes", "source", "message", "fetched_at", "reason"],
      rows,
      (r) => [r.observedAt, r.line, r.kind, intOrNull(r.delayMinutes), r.source, r.message, r.fetchedAt, r.reason],
    );
  }

  async appendTrains(rows: TrainObservation[]): Promise<void> {
    await insertRows(
      this.pool,
      "train_observations",
      ["observed_at", "service_date", "line", "operator", "train_type", "train_name", "train_number", "direction", "delay_minutes", "station_id", "station_name", "position", "reason"],
      rows,
      (r) => [
        r.observedAt, r.serviceDate, r.line, r.operator, r.trainType, r.trainName, r.trainNumber, r.direction,
        Math.round(r.delayMinutes), r.stationId, r.stationName, r.position, r.reason,
      ],
    );
  }

  async appendWeather(rows: WeatherObservation[]): Promise<void> {
    await insertRows(
      this.pool,
      "weather_observations",
      ["observed_at", "location", "latitude", "longitude", "lines", "weather_time", "temperature_c", "precipitation_mm", "snowfall_cm", "wind_speed_kmh", "wind_gusts_kmh", "weather_code", "missing", "reason"],
      rows,
      (r) => [
        r.observedAt, r.location, r.latitude, r.longitude, r.lines, r.weatherTime, r.temperatureC, r.precipitationMm,
        r.snowfallCm, r.windSpeedKmh, r.windGustsKmh, intOrNull(r.weatherCode), r.missing, r.reason,
      ],
    );
  }

  async appendNotices(rows: NoticeObservation[]): Promise<void> {
    await insertRows(
      this.pool,
      "notice_observations",
      ["observed_at", "line", "source", "kind", "delay_minutes", "message"],
      rows,
      (r) => [r.observedAt, r.line, r.source, r.kind, intOrNull(r.delayMinutes), r.message],
    );
  }

  async appendPositions(rows: PositionObservation[]): Promise<void> {
    await insertRows(
      this.pool,
      "train_positions",
      ["observed_at", "line", "source", "train_id", "direction", "from_station", "to_station", "delay_minutes"],
      rows,
      (r) => [r.observedAt, r.line, r.source, r.trainId, r.direction, r.fromStation, r.toStation, intOrNull(r.delayMinutes)],
    );
    await this.prunePositions();
  }

  /**
   * Retention for `train_positions` (roughly 100-200k rows a day): at most once an hour, delete rows older
   * than POSITIONS_RETENTION_DAYS (default 7) so the free Postgres plan (1 GB) does not fill up. The
   * anomaly detector keeps its own learned dwell state in kv_store, so old positions are not needed.
   */
  private lastPositionPrune = 0;
  private async prunePositions(now = Date.now()): Promise<void> {
    if (now - this.lastPositionPrune < 60 * 60_000) return;
    this.lastPositionPrune = now;
    const days = positionRetentionDays();
    try {
      await this.pool.query("DELETE FROM train_positions WHERE observed_at < $1", [new Date(now - days * 86_400_000).toISOString()]);
    } catch (err) {
      this.logger.error(`[postgres] train_positions prune failed: ${(err as Error).message}`);
    }
  }

  private async query<T>(spec: TableSpec<T>, q: HistoryQuery): Promise<T[]> {
    const params: unknown[] = [q.from.toISOString(), q.to.toISOString()];
    let where = "observed_at >= $1 AND observed_at < $2";
    if (q.line) {
      params.push(q.line);
      where += ` AND ${spec.lineFilter}`;
    }
    params.push(q.limit);
    const sql = `SELECT ${spec.select} FROM ${spec.table} WHERE ${where} ORDER BY observed_at, id LIMIT $${params.length}`;
    const res = await this.pool.query(sql, params);
    return res.rows.map(spec.map);
  }

  queryLines(q: HistoryQuery) { return this.query(LINE_SPEC, q); }
  queryTrains(q: HistoryQuery) { return this.query(TRAIN_SPEC, q); }
  queryWeather(q: HistoryQuery) { return this.query(WEATHER_SPEC, q); }
  queryNotices(q: HistoryQuery) { return this.query(NOTICE_SPEC, q); }
  queryPositions(q: HistoryQuery) { return this.query(POSITION_SPEC, q); }

  async latestLines(): Promise<LineObservation[]> {
    const res = await this.pool.query(
      `SELECT DISTINCT ON (line) ${LINE_SPEC.select} FROM line_observations ORDER BY line, observed_at DESC, id DESC`,
    );
    return res.rows.map(toLine);
  }

  /** Keyset pagination on (observed_at, id), so memory stays flat however large the range. */
  private async *scan<T>(spec: TableSpec<T>, range: TimeRange, batchSize: number): AsyncIterable<T> {
    let cursor: { at: string; id: string } | null = null;
    for (;;) {
      const params: unknown[] = [range.from.toISOString(), range.to.toISOString()];
      let where = "observed_at >= $1 AND observed_at < $2";
      if (cursor) {
        params.push(cursor.at, cursor.id);
        where += " AND (observed_at, id) > ($3, $4)";
      }
      params.push(batchSize);
      const res = await this.pool.query<Row>(
        `SELECT ${spec.select} FROM ${spec.table} WHERE ${where} ORDER BY observed_at, id LIMIT $${params.length}`,
        params,
      );
      for (const r of res.rows) yield spec.map(r);
      if (res.rows.length < batchSize) return;
      const last = res.rows[res.rows.length - 1]!;
      cursor = { at: iso(last.observed_at), id: String(last.id) };
    }
  }

  async *iterate(range: TimeRange, opts: { types?: HistoryRecordType[]; batchSize?: number } = {}): AsyncIterable<HistoryRecord> {
    const types = new Set(opts.types ?? ALL_RECORD_TYPES);
    const n = Math.max(1, opts.batchSize ?? 1000);
    if (types.has("line")) for await (const row of this.scan(LINE_SPEC, range, n)) yield { type: "line", row };
    if (types.has("train")) for await (const row of this.scan(TRAIN_SPEC, range, n)) yield { type: "train", row };
    if (types.has("weather")) for await (const row of this.scan(WEATHER_SPEC, range, n)) yield { type: "weather", row };
    if (types.has("notice")) for await (const row of this.scan(NOTICE_SPEC, range, n)) yield { type: "notice", row };
  }

  async close(): Promise<void> {
    if (this.ownsPool) await this.pool.end();
  }
}

/** Days of train positions kept in Postgres (POSITIONS_RETENTION_DAYS, 1-90, default 7). */
export function positionRetentionDays(env: Record<string, string | undefined> = process.env): number {
  const n = Number(env.POSITIONS_RETENTION_DAYS);
  return Number.isFinite(n) && n >= 1 ? Math.min(90, Math.floor(n)) : 7;
}
