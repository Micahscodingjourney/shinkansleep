import type { HistoryStore } from "../../history/store.js";
import type { PositionObservation } from "../../history/types.js";
import { catalogStation, isPositionLine } from "../../positions/stations.js";
import type { LineId } from "../../types.js";
import { binTime, HistoryBinner } from "../foundation/export.js";
import { MAX_GAP_MIN } from "../labels.js";
import { MIN_MS } from "../time.js";
import { type KindName, STEP_MS, StateGrid } from "./features.js";
import type { Network } from "./network.js";

/**
 * Network state from the server's history: line bins exactly as `GET /v1/admin/history-export` makes them
 * (ml/foundation/export.ts `HistoryBinner`), and train positions binned per (line, catalog station, 15 min)
 * as `GET /v1/admin/history-export/positions` exports them for the trainer.
 */

export type GraphHistory = Pick<HistoryStore, "iterate"> & Partial<Pick<HistoryStore, "queryPositions">>;

export const POSITIONS_CSV_HEADER = "line,t,station,maxDelayMin,trains";
/** Positions are read in slices of this length (each slice is one query, bounded by POSITION_SLICE_LIMIT rows). */
const POSITION_SLICE_MIN = 30;
const POSITION_SLICE_LIMIT = 200_000;
/** Positions are kept 7 days by default (POSITIONS_RETENTION_DAYS); the export allows up to 14. */
export const POSITIONS_EXPORT_MAX_DAYS = 14;

/** Catalog station a position row is attributed to: where the train is, or the station it last passed. */
export function positionStation(row: Pick<PositionObservation, "line" | "fromStation">): string | null {
  if (!isPositionLine(row.line)) return null;
  return catalogStation(row.line, row.fromStation);
}

/**
 * Aggregates position rows into (line, station, bin) cells: the largest delay (minutes) and the number of
 * observations. Rows on stations outside the catalog still mark the line as covered (station "").
 */
export class PositionBinner {
  private readonly cells = new Map<string, { max: number | null; n: number }>();

  push(row: PositionObservation): void {
    const t = Date.parse(row.observedAt);
    if (!Number.isFinite(t)) return;
    const bin = Math.floor(t / STEP_MS) * STEP_MS;
    const station = positionStation(row) ?? "";
    const key = `${row.line}|${bin}|${station}`;
    const c = this.cells.get(key) ?? { max: null, n: 0 };
    c.n++;
    if (row.delayMinutes !== null && Number.isFinite(row.delayMinutes)) c.max = Math.max(c.max ?? 0, Math.max(0, row.delayMinutes));
    this.cells.set(key, c);
  }

  /** CSV rows (no header), sorted by bin, line, station. */
  rows(): string[] {
    return [...this.cells.entries()]
      .map(([k, c]) => {
        const [line, bin, station] = k.split("|") as [string, string, string];
        return { line, bin: Number(bin), station, c };
      })
      .sort((a, b) => a.bin - b.bin || a.line.localeCompare(b.line) || a.station.localeCompare(b.station))
      .map((r) => `${r.line},${binTime(r.bin)},${r.station},${r.c.max ?? ""},${r.c.n}`);
  }

  into(grid: StateGrid): void {
    for (const [k, c] of this.cells) {
      const [line, bin, station] = k.split("|") as [LineId, string, string];
      grid.setNode(line, station, Number(bin), c.max ?? NaN);
    }
  }

  get size(): number {
    return this.cells.size;
  }
}

/** Read positions in [from, to) slice by slice (memory stays bounded); no-op when the store keeps none. */
export async function readPositions(history: GraphHistory, from: number, to: number, onRow: (r: PositionObservation) => void): Promise<void> {
  if (!history.queryPositions) return;
  const slice = POSITION_SLICE_MIN * MIN_MS;
  for (let a = from; a < to; a += slice) {
    const rows = await history.queryPositions({ from: new Date(a), to: new Date(Math.min(to, a + slice)), limit: POSITION_SLICE_LIMIT });
    for (const r of rows) onRow(r);
  }
}

/** Positions export CSV for [from, to) (header first). */
export async function positionsCsv(history: GraphHistory, from: Date, to: Date): Promise<string> {
  const binner = new PositionBinner();
  await readPositions(history, from.getTime(), to.getTime(), (r) => binner.push(r));
  const rows = binner.rows();
  return [POSITIONS_CSV_HEADER, ...rows].join("\n") + "\n";
}

/** Grid of bins [from, to) filled from history (line states and, where kept, positions). */
export async function gridFromHistory(net: Network, history: GraphHistory, from: number, to: number, opts: { positions?: boolean; positionsFrom?: number } = {}): Promise<StateGrid> {
  const grid = new StateGrid(net, from, Math.max(0, Math.ceil((to - Math.floor(from / STEP_MS) * STEP_MS) / STEP_MS)));
  const binner = new HistoryBinner(grid.t0, to, (csvLine) => {
    const [line, t, d, kind] = csvLine.split(",") as [LineId, string, string, KindName];
    grid.setLine(line, Date.parse(t), Number(d), kind);
  });
  for await (const rec of history.iterate({ from: new Date(grid.t0 - (MAX_GAP_MIN + 15) * MIN_MS), to: new Date(to) }, { types: ["line"], batchSize: 5000 })) {
    if (rec.type === "line") binner.push(rec.row);
  }
  binner.finish();
  if (opts.positions !== false) {
    const pb = new PositionBinner();
    await readPositions(history, Math.max(grid.t0, opts.positionsFrom ?? grid.t0), to, (r) => pb.push(r));
    pb.into(grid);
  }
  return grid;
}
