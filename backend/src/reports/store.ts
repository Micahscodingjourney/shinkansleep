import type pg from "pg";
import type { CrowdReport, CrowdReportKind } from "../history/types.js";
import { isLineId, type LineId } from "../types.js";

export type { CrowdReport, CrowdReportKind } from "../history/types.js";

/** Storage for crowd reports (POST /v1/reports). Rows ordered by receivedAt ascending. */
export interface ReportStore {
  readonly kind: string;
  add(report: CrowdReport): Promise<void>;
  /** Reports received in [from, to), optionally for one line. */
  list(q: { from: Date; to: Date; line?: LineId; limit?: number }): Promise<CrowdReport[]>;
  /** Latest report from this device for (line, kind) at or after `since`, for duplicate rejection. */
  findRecent(deviceHash: string, line: LineId, kind: CrowdReportKind, since: Date): Promise<CrowdReport | null>;
}

/** Bounded in-memory store (default 20 000 reports; oldest dropped first). */
export class MemoryReportStore implements ReportStore {
  readonly kind = "memory";
  private readonly reports: CrowdReport[] = [];
  constructor(private readonly capacity = 20_000) {}

  async add(report: CrowdReport): Promise<void> {
    this.reports.push({ ...report });
    if (this.reports.length > this.capacity) this.reports.splice(0, this.reports.length - this.capacity);
  }

  async list(q: { from: Date; to: Date; line?: LineId; limit?: number }): Promise<CrowdReport[]> {
    const from = q.from.getTime();
    const to = q.to.getTime();
    const out = this.reports
      .filter((r) => {
        const at = Date.parse(r.receivedAt);
        return at >= from && at < to && (!q.line || r.line === q.line);
      })
      .sort((a, b) => Date.parse(a.receivedAt) - Date.parse(b.receivedAt))
      .map((r) => ({ ...r }));
    return q.limit === undefined ? out : out.slice(0, q.limit);
  }

  async findRecent(deviceHash: string, line: LineId, kind: CrowdReportKind, since: Date): Promise<CrowdReport | null> {
    const s = since.getTime();
    for (let i = this.reports.length - 1; i >= 0; i--) {
      const r = this.reports[i]!;
      if (r.deviceHash === deviceHash && r.line === line && r.kind === kind && Date.parse(r.receivedAt) >= s) return { ...r };
    }
    return null;
  }
}

const toReport = (r: Record<string, unknown>): CrowdReport => {
  const line = String(r.line);
  if (!isLineId(line)) throw new Error(`unexpected line id in database: ${line}`);
  return {
    id: String(r.id),
    receivedAt: (r.received_at instanceof Date ? r.received_at : new Date(String(r.received_at))).toISOString(),
    line,
    kind: String(r.kind) as CrowdReportKind,
    station: (r.station as string | null) ?? null,
    deviceHash: String(r.device_hash),
  };
};

/** Crowd reports in the `crowd_reports` table (created by the history migrations). */
export class PostgresReportStore implements ReportStore {
  readonly kind = "postgres";
  constructor(private readonly pool: Pick<pg.Pool, "query">) {}

  async add(r: CrowdReport): Promise<void> {
    await this.pool.query(
      "INSERT INTO crowd_reports (id, received_at, line, kind, station, device_hash) VALUES ($1,$2,$3,$4,$5,$6) ON CONFLICT (id) DO NOTHING",
      [r.id, r.receivedAt, r.line, r.kind, r.station, r.deviceHash],
    );
  }

  async list(q: { from: Date; to: Date; line?: LineId; limit?: number }): Promise<CrowdReport[]> {
    const params: unknown[] = [q.from.toISOString(), q.to.toISOString()];
    let where = "received_at >= $1 AND received_at < $2";
    if (q.line) {
      params.push(q.line);
      where += ` AND line = $${params.length}`;
    }
    params.push(q.limit ?? 100_000);
    const res = await this.pool.query(
      `SELECT id, received_at, line, kind, station, device_hash FROM crowd_reports WHERE ${where} ORDER BY received_at, id LIMIT $${params.length}`,
      params,
    );
    return res.rows.map(toReport);
  }

  async findRecent(deviceHash: string, line: LineId, kind: CrowdReportKind, since: Date): Promise<CrowdReport | null> {
    const res = await this.pool.query(
      "SELECT id, received_at, line, kind, station, device_hash FROM crowd_reports WHERE device_hash = $1 AND line = $2 AND kind = $3 AND received_at >= $4 ORDER BY received_at DESC LIMIT 1",
      [deviceHash, line, kind, since.toISOString()],
    );
    return res.rows[0] ? toReport(res.rows[0]) : null;
  }
}
