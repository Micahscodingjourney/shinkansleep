import type { StatusAggregator } from "../aggregator.js";
import type { KeyValueStore } from "../history/kv.js";
import type { DelayPredictor } from "../ml/predictor.js";
import type { HistoryReader } from "../ml/types.js";
import { TokenBucketLimiter } from "../reports/rateLimit.js";
import type { ReportStore } from "../reports/store.js";
import { HeartbeatThinner, type LineObservation } from "../history/types.js";
import type { LineId, ShinkansenLineId } from "../types.js";
import { isShinkansenLine, SHINKANSEN_LINES } from "../types.js";
import { fallbackPersistence } from "../ml/distributionService.js";
import { type AnalystTrace, type DisruptionAnalysis, DisruptionAnalyst, statusHash } from "./analyst.js";
import { type CrowdBelief, fuseCrowd, MAX_AGE_MIN, ReputationStore, scoreReports, toFusionReport } from "./crowd.js";
import { type Incident, incidentsFromHistory } from "./incidents.js";
import { clearanceInterval, persistenceProbability } from "./survival.js";
import type { LlmClient } from "./llm.js";
import { IncidentIndex } from "./retrieval.js";
import type { AnalystData } from "./tools.js";

export interface DisruptionServiceDeps {
  aggregator: Pick<StatusAggregator, "get">;
  history: HistoryReader;
  predictor?: DelayPredictor | null;
  llm: LlmClient | null;
  model?: string;
  /** Claude analyses per hour across all lines (AI_MAX_CALLS_PER_HOUR, default 30). */
  maxCallsPerHour?: number;
  /** Days of history for the incident index (default 365). */
  incidentDays?: number;
  now?: () => Date;
  logger?: Pick<Console, "log" | "warn" | "error">;
}

const INDEX_TTL_MS = 30 * 60_000;

/**
 * One analysis per (line, status) change, shared by all users. The rule-based analysis is computed on the
 * request path and cached; the Claude analysis runs in the background (rate limited) and replaces the
 * cache entry only when it passes validation and the status has not changed meanwhile.
 */
export class DisruptionService {
  readonly analyst: DisruptionAnalyst;
  private index = new IncidentIndex([]);
  private indexBuiltAt = 0;
  private indexBuilding: Promise<void> | null = null;
  private readonly cache = new Map<LineId, { hash: string; analysis: DisruptionAnalysis; trace: AnalystTrace }>();
  private readonly inflight = new Map<LineId, Promise<unknown>>();
  private readonly limiter: TokenBucketLimiter;
  private readonly perHour: number;
  private readonly now: () => Date;
  readonly data: AnalystData;

  constructor(private readonly deps: DisruptionServiceDeps) {
    this.now = deps.now ?? (() => new Date());
    const perHour = Math.max(0, deps.maxCallsPerHour ?? 30);
    this.perHour = perHour;
    this.limiter = new TokenBucketLimiter(Math.max(1, perHour), perHour / 3600, () => this.now().getTime());
    this.data = {
      status: (line) => deps.aggregator.get(line),
      notices: async (line, from, to) => {
        const rows = await deps.history.queryNotices({ from, to, line, limit: 500 });
        return rows.reverse().map((r) => ({ observedAt: r.observedAt, kind: r.kind, message: r.message }));
      },
      index: () => this.index,
      // The ordinal forecast covers the Shinkansen only; for commuter lines the tool reports an error.
      forecast: deps.predictor
        ? (line, dep) => (isShinkansenLine(line) ? deps.predictor!.forecast(line, dep) : Promise.reject(new Error("no forecast for this line")))
        : undefined,
    };
    this.analyst = new DisruptionAnalyst({ llm: deps.llm, data: this.data, now: this.now, model: deps.model, logger: deps.logger });
  }

  get llmEnabled(): boolean {
    return !!this.deps.llm;
  }

  /** Rebuild the incident index from history (at most every 30 min). */
  async ensureIndex(force = false): Promise<IncidentIndex> {
    if (!force && Date.now() - this.indexBuiltAt < INDEX_TTL_MS && this.indexBuiltAt) return this.index;
    this.indexBuilding ??= (async () => {
      try {
        const to = this.now();
        const from = new Date(to.getTime() - (this.deps.incidentDays ?? 365) * 86_400_000);
        this.index = new IncidentIndex(await incidentsFromHistory(this.deps.history, from, to));
        this.indexBuiltAt = Date.now();
      } catch (err) {
        this.deps.logger?.warn(`[ai] incident index rebuild failed: ${(err as Error)?.message ?? err}`);
      } finally {
        this.indexBuilding = null;
      }
    })();
    await this.indexBuilding;
    return this.index;
  }

  /**
   * P(a disruption on `line` that has lasted elapsedMin still lasts deltaMin more), from the incident index's
   * Kaplan-Meier curve for the line family; exponential fallback (median 45 min) with too few incidents.
   * Used by the delay distributions to condition on a live delay. Synchronous: uses the current index and
   * starts a rebuild in the background when it is stale.
   */
  persistence(line: LineId, elapsedMin: number, deltaMin: number): number {
    if (!this.indexBuiltAt || Date.now() - this.indexBuiltAt > INDEX_TTL_MS) void this.ensureIndex();
    return persistenceProbability(this.index.incidents, line, elapsedMin, deltaMin) ?? fallbackPersistence(line, elapsedMin, deltaMin);
  }

  /** The open incident on `line` in the index (start of the current disruption), if any. */
  private currentIncident(line: LineId, now: Date): Incident | null {
    let best: Incident | null = null;
    for (const i of this.index.incidents) {
      if (i.line !== line || i.end !== null) continue;
      if (now.getTime() - Date.parse(i.lastSeen) > 2 * 3_600_000) continue;
      if (!best || Date.parse(i.start) > Date.parse(best.start)) best = i;
    }
    return best;
  }

  /** The analysis with a clearance interval for now attached (the interval depends on the time, the cache does not). */
  private withInterval(line: LineId, a: DisruptionAnalysis): DisruptionAnalysis {
    const now = this.now();
    try {
      const cur = this.currentIncident(line, now);
      const iv = clearanceInterval(this.index.incidents, { line, cause: a.cause, startedAt: cur ? new Date(cur.start) : now, now });
      if (!iv) return a;
      const { n: intervalN, ...rest } = iv;
      return { ...a, clearance: { ...a.clearance, ...rest, intervalN } };
    } catch (err) {
      this.deps.logger?.warn(`[ai] clearance interval failed for ${line}: ${(err as Error)?.message ?? err}`);
      return a;
    }
  }

  /** The analysis for the line's current status, or null when the line is not delayed/suspended. */
  async get(line: LineId): Promise<DisruptionAnalysis | null> {
    const a = await this.analysis(line);
    return a ? this.withInterval(line, a) : null;
  }

  private async analysis(line: LineId): Promise<DisruptionAnalysis | null> {
    const status = await this.deps.aggregator.get(line);
    if (status.kind !== "delayed" && status.kind !== "suspended") return null;
    const hash = statusHash(status);
    const hit = this.cache.get(line);
    if (hit && hit.hash === hash) return hit.analysis;
    await this.ensureIndex();
    const rules = await this.analyst.rules(line, status);
    this.cache.set(line, { hash, ...rules });
    if (this.deps.llm && this.perHour > 0 && !this.inflight.has(line) && this.limiter.take("claude") === 0) {
      const job = this.analyst
        .analyzeDetailed(line, status)
        .then((r) => {
          if (r.trace.source === "claude" && this.cache.get(line)?.hash === hash) this.cache.set(line, { hash, ...r });
          this.deps.logger?.log(
            `[ai] ${line} analysis source=${r.trace.source} turns=${r.trace.turns} ms=${r.trace.latencyMs} in=${r.trace.usage.inputTokens} cached=${r.trace.usage.cacheReadTokens} out=${r.trace.usage.outputTokens}${r.trace.failure ? ` failure=${r.trace.failure}` : ""}`,
          );
        })
        .catch((err) => this.deps.logger?.error(`[ai] background analysis failed: ${(err as Error)?.message ?? err}`))
        .finally(() => this.inflight.delete(line));
      this.inflight.set(line, job);
    }
    return rules.analysis;
  }

  /** Wait for background analyses (tests). */
  async settle(): Promise<void> {
    await Promise.all([...this.inflight.values()]);
  }
}

export interface CrowdServiceDeps {
  reports: ReportStore;
  history: HistoryReader;
  kv: KeyValueStore;
  aggregator: Pick<StatusAggregator, "get">;
  predictor?: DelayPredictor | null;
  now?: () => Date;
}

export class CrowdService {
  private readonly reputation: ReputationStore;
  private readonly now: () => Date;
  constructor(private readonly deps: CrowdServiceDeps) {
    this.reputation = new ReputationStore(deps.kv);
    this.now = deps.now ?? (() => new Date());
  }

  async belief(line: ShinkansenLineId): Promise<CrowdBelief> {
    const now = this.now();
    const [status, stored, rep] = await Promise.all([
      this.deps.aggregator.get(line),
      this.deps.reports.list({ from: new Date(now.getTime() - MAX_AGE_MIN * 60_000), to: new Date(now.getTime() + 1), line }),
      this.reputation.load(now.getTime()),
    ]);
    let p10: number | null = null;
    if (status.kind === "normal" || status.kind === "notice") {
      try {
        p10 = (await this.deps.predictor?.forecast(line, new Date(now.getTime() + 30 * 60_000)))?.thresholds[0]?.p ?? null;
      } catch {
        p10 = null;
      }
    }
    const reports = stored.map(toFusionReport).filter((r): r is NonNullable<typeof r> => r !== null);
    return fuseCrowd(status, p10, reports, rep.map, now);
  }

  /** Score reports whose 30-min settling window has passed since the last run (nightly job). */
  async updateReputation(): Promise<{ scored: number; skipped: number; scoredThrough: string }> {
    const now = this.now();
    const rep = await this.reputation.load(0);
    const until = new Date(now.getTime() - 30 * 60_000);
    const from = rep.scoredThrough ? new Date(rep.scoredThrough) : new Date(until.getTime() - 30 * 86_400_000);
    if (from >= until) return { scored: 0, skipped: 0, scoredThrough: until.toISOString() };
    const stored = await this.deps.reports.list({ from, to: until });
    // Per Shinkansen line (rows come oldest first; one query over all lines could stop short of recent rows).
    const byLine = new Map<ShinkansenLineId, LineObservation[]>();
    for (const line of SHINKANSEN_LINES) {
      const thin = new HeartbeatThinner(15 * 60_000);
      const rows = await this.deps.history.queryLines({ from: new Date(from.getTime() - 2 * 3_600_000), to: now, line, limit: 200_000 });
      byLine.set(line, rows.filter((r) => thin.keep(r)));
    }
    const reports = stored.map(toFusionReport).filter((r): r is NonNullable<typeof r> => r !== null);
    const res = scoreReports(reports, byLine, rep.map);
    await this.reputation.save(rep.map, until.toISOString(), now.getTime());
    return { ...res, scoredThrough: until.toISOString() };
  }
}
