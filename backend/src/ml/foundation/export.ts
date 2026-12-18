import type { LineObservation } from "../../history/types.js";
import type { LineId, LineStatusKind } from "../../types.js";
import { intervalOfRow } from "../distribution.js";
import { MAX_GAP_MIN } from "../labels.js";
import { MIN_MS } from "../time.js";
import type { HistoryReader } from "../types.js";

/**
 * `GET /v1/admin/history-export`: compact CSV of 15-min bins per line for the foundation-forecast job.
 *
 *   line,t,maxDelayMin,kind
 *   yamanote,2026-12-01T00:00Z,0,normal
 *
 * One row per line and bin [t, t + 15 min) in which the line's state is known: the state in effect at the bin
 * start (the last row before it, if no older than MAX_GAP_MIN, the recorder's "down" limit) and every row inside
 * the bin. `maxDelayMin` is the largest *lower bound* of the delay those rows imply (ml/distribution.ts
 * `intervalOfRow`: normal/notice 0, "delayed" without minutes the source's reporting threshold, 15 on
 * commuter lines, suspended 60); `kind` is the worst kind (suspended > delayed > notice > normal). Bins where the
 * recorder was down or the status was unknown are left out: missing, never "normal".
 * Rows are ordered by bin, then by the order lines appear. Streams from the history store: memory stays flat.
 */

export const EXPORT_BIN_MIN = 15;
export const EXPORT_DEFAULT_DAYS = 35;
export const EXPORT_MAX_DAYS = 92;
export const CSV_HEADER = "line,t,maxDelayMin,kind";

const RANK: Record<Exclude<LineStatusKind, "unknown">, number> = { normal: 0, notice: 1, delayed: 2, suspended: 3 };
const KIND_OF_RANK = ["normal", "notice", "delayed", "suspended"] as const;

interface State {
  /** Last row's time and what it said (null: unknown). */
  lastT: number;
  last: { lo: number; rank: number } | null;
  /** Open bin being accumulated. */
  bin: number;
  max: number;
  rank: number;
  has: boolean;
}

/** ISO minute precision: "2026-12-01T00:15Z". */
export const binTime = (t: number) => new Date(t).toISOString().slice(0, 16) + "Z";

export class HistoryBinner {
  private readonly st = new Map<LineId, State>();
  private readonly step = EXPORT_BIN_MIN * MIN_MS;
  private readonly from: number;

  /** Bins in [from, to) are emitted (from is aligned down to 15 min). `emit` gets one CSV line (no newline). */
  constructor(
    from: number,
    private readonly to: number,
    private readonly emit: (line: string) => void,
    private readonly lines?: ReadonlySet<LineId>,
  ) {
    this.from = Math.floor(from / this.step) * this.step;
  }

  private valid(s: State, at: number): boolean {
    return s.last !== null && at - s.lastT <= MAX_GAP_MIN * MIN_MS;
  }

  private close(line: LineId, s: State): void {
    if (s.has && s.bin >= this.from && s.bin < this.to) this.emit(`${line},${binTime(s.bin)},${s.max},${KIND_OF_RANK[s.rank]}`);
  }

  /** Close the open bin and every bin before `until` (exclusive), carrying the last state while valid. */
  private advance(line: LineId, s: State, until: number): void {
    while (s.bin + this.step <= until) {
      this.close(line, s);
      s.bin += this.step;
      if (this.valid(s, s.bin)) {
        s.max = s.last!.lo;
        s.rank = s.last!.rank;
        s.has = true;
      } else s.has = false;
      // Skip long runs of empty bins quickly.
      if (!s.has && s.bin + this.step <= until) s.bin = Math.floor((until - 1) / this.step) * this.step;
    }
  }

  push(row: LineObservation): void {
    if (this.lines && !this.lines.has(row.line)) return;
    const t = Date.parse(row.observedAt);
    if (!Number.isFinite(t)) return;
    const b = Math.floor(t / this.step) * this.step;
    let s = this.st.get(row.line);
    if (!s) {
      s = { lastT: t, last: null, bin: b, max: 0, rank: 0, has: false };
      this.st.set(row.line, s);
    } else if (b > s.bin) this.advance(row.line, s, b);
    else if (t < s.lastT) return; // out of order: ignore
    const iv = intervalOfRow(row.line, row);
    s.lastT = t;
    if (!iv || row.kind === "unknown") {
      s.last = null;
      return;
    }
    const lo = Math.round(Math.min(iv.lo, 24 * 60));
    const rank = RANK[row.kind as keyof typeof RANK];
    s.last = { lo, rank };
    s.max = s.has ? Math.max(s.max, lo) : lo;
    s.rank = s.has ? Math.max(s.rank, rank) : rank;
    s.has = true;
  }

  /** Close everything up to `to`. */
  finish(): void {
    for (const [line, s] of this.st) {
      this.advance(line, s, this.to);
      if (s.bin < this.to && s.bin + this.step > this.to) this.close(line, s);
    }
  }
}

/** Streams the CSV in chunks of about 64 KB (header first). */
export async function* historyCsv(history: Pick<HistoryReader, "iterate">, from: Date, to: Date, lines?: ReadonlySet<LineId>): AsyncGenerator<string> {
  let buf = CSV_HEADER + "\n";
  const out: string[] = [];
  const binner = new HistoryBinner(from.getTime(), to.getTime(), (l) => out.push(l), lines);
  const flush = () => {
    if (out.length) {
      buf += out.join("\n") + "\n";
      out.length = 0;
    }
  };
  for await (const rec of history.iterate({ from: new Date(from.getTime() - (MAX_GAP_MIN + EXPORT_BIN_MIN) * MIN_MS), to }, { types: ["line"], batchSize: 5000 })) {
    if (rec.type !== "line") continue;
    binner.push(rec.row);
    if (out.length >= 1500) {
      flush();
      yield buf;
      buf = "";
    }
  }
  binner.finish();
  flush();
  if (buf) yield buf;
}
