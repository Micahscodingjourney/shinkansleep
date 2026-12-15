import { LINES, type LineId, type LineStatus, unknownStatus } from "./types.js";
import type { StatusProvider } from "./providers/types.js";

export interface AggregatorOptions {
  /** Cache TTL for the aggregate result. Default 60 s. */
  ttlMs?: number;
  /** Per-provider timeout. Default 10 s. */
  timeoutMs?: number;
  /** On provider failure, reuse its last good result if younger than this. Default 10 min (app's staleness limit). */
  maxStaleMs?: number;
  now?: () => Date;
  logger?: Pick<Console, "warn">;
}

export interface Snapshot {
  generatedAt: string;
  lines: LineStatus[];
}

/**
 * Combines providers (given in priority order) into one status per line. Never throws.
 * For each line:
 *  1. an `authoritative` provider's answer (MOCK_STATUS) wins outright;
 *  2. else the first "delayed"/"suspended" answer (several operators can see the same line,
 *     e.g. JR East and JR West both run the Hokuriku Shinkansen, so a disruption seen by
 *     either one must not be hidden by the other's "normal");
 *  3. else the first "normal"/"notice" answer;
 *  4. else the first "unknown" answer, else a synthesized "unknown".
 */
export class StatusAggregator {
  private cache: { at: number; snapshot: Snapshot } | null = null;
  private inflight: Promise<Snapshot> | null = null;
  private lastGood = new Map<string, { at: number; statuses: LineStatus[] }>();
  private readonly ttlMs: number;
  private readonly timeoutMs: number;
  private readonly maxStaleMs: number;
  private readonly now: () => Date;
  private readonly logger: Pick<Console, "warn">;

  constructor(readonly providers: readonly StatusProvider[], opts: AggregatorOptions = {}) {
    this.ttlMs = opts.ttlMs ?? 60_000;
    this.timeoutMs = opts.timeoutMs ?? 10_000;
    this.maxStaleMs = opts.maxStaleMs ?? 10 * 60_000;
    this.now = opts.now ?? (() => new Date());
    this.logger = opts.logger ?? console;
  }

  async getAll(): Promise<Snapshot> {
    const nowMs = this.now().getTime();
    if (this.cache && nowMs - this.cache.at < this.ttlMs) return this.cache.snapshot;
    if (!this.inflight) {
      this.inflight = this.refresh().finally(() => {
        this.inflight = null;
      });
    }
    return this.inflight;
  }

  async get(line: LineId): Promise<LineStatus> {
    const snap = await this.getAll();
    return snap.lines.find((s) => s.line === line) ?? unknownStatus(line, "none", "No status available", this.now());
  }

  private async runProvider(p: StatusProvider): Promise<LineStatus[]> {
    const started = this.now();
    try {
      const ctrl = new AbortController();
      let timer: NodeJS.Timeout | undefined;
      const timeout = new Promise<never>((_, reject) => {
        timer = setTimeout(() => {
          ctrl.abort();
          reject(new Error(`timed out after ${this.timeoutMs} ms`));
        }, this.timeoutMs);
      });
      // Race too: a provider that ignores the signal must not hang the aggregate.
      const res = await Promise.race([p.fetchStatuses(ctrl.signal), timeout]).finally(() => clearTimeout(timer));
      this.lastGood.set(p.name, { at: started.getTime(), statuses: res });
      return res;
    } catch (err) {
      this.logger.warn(`[aggregator] provider ${p.name} failed: ${(err as Error)?.message ?? err}`);
      const prev = this.lastGood.get(p.name);
      if (prev && started.getTime() - prev.at <= this.maxStaleMs) return prev.statuses; // keeps original fetchedAt
      return p.lines.map((line) =>
        unknownStatus(line, p.name, "Status source temporarily unavailable; alarm stays at normal time.", started),
      );
    }
  }

  private async refresh(): Promise<Snapshot> {
    const results = await Promise.all(this.providers.map((p) => this.runProvider(p)));
    const now = this.now();
    const lines: LineStatus[] = LINES.map((line) => {
      let firstDisrupted: LineStatus | undefined;
      let firstKnown: LineStatus | undefined;
      let firstUnknown: LineStatus | undefined;
      for (const [i, res] of results.entries()) {
        const s = res.find((x) => x.line === line);
        if (!s) continue;
        if (this.providers[i]!.authoritative && s.kind !== "unknown") return s;
        if (s.kind === "delayed" || s.kind === "suspended") firstDisrupted ??= s;
        else if (s.kind === "unknown") firstUnknown ??= s;
        else firstKnown ??= s;
      }
      return (
        firstDisrupted ?? firstKnown ?? firstUnknown ??
        unknownStatus(line, "none", "No status source configured for this line.", now)
      );
    });
    const snapshot = { generatedAt: now.toISOString(), lines };
    this.cache = { at: now.getTime(), snapshot };
    return snapshot;
  }
}
