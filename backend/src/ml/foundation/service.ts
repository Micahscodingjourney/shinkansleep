import type { KeyValueStore } from "../../history/kv.js";
import { isShinkansenLine, type LineId } from "../../types.js";
import type { EmpiricalPrior } from "../empirical.js";
import type { HistoryReader } from "../types.js";
import { evaluateGate } from "./gate.js";
import { binsFromRun, foundationModelVersion, runCovers } from "./quantiles.js";
import { type UploadIssue, validateUpload } from "./schema.js";
import { FOUNDATION_KV_KEY, type FoundationSource, type StoredFoundationSet } from "./types.js";

export interface FoundationServiceDeps {
  kv: KeyValueStore | null;
  history: Pick<HistoryReader, "iterate">;
  /** The empirical prior currently served (DelayDistributionService.empiricalPrior()). */
  prior: () => EmpiricalPrior;
  now: () => Date;
  logger?: Pick<Console, "log" | "warn">;
}

export type IngestResult =
  | { ok: true; set: FoundationSummary }
  | { ok: false; status: 400 | 409 | 503; error: string; issues?: UploadIssue[] };

/** The stored set without its quantiles (admin responses, logs). */
export type FoundationSummary = Omit<StoredFoundationSet, "forecast"> & { forecast: { issuedAt: string; lines: number; steps: number; servedLines: LineId[] } };

/**
 * Holds the latest validated foundation forecast set and serves it per commuter line when that line passed the
 * rolling backtest gate. Persisted in the KV store (Postgres `kv_store` on Render) under `ml:foundation:v1`, so
 * a restart or a sleeping free instance keeps it. Never throws to callers on the serving path.
 */
export class FoundationForecastService implements FoundationSource {
  private set: StoredFoundationSet | null = null;
  private ingesting = false;

  constructor(private readonly deps: FoundationServiceDeps) {}

  async init(): Promise<void> {
    if (!this.deps.kv) return;
    try {
      const s = await this.deps.kv.get<StoredFoundationSet>(FOUNDATION_KV_KEY);
      if (s && s.schemaVersion === 1 && s.forecast && s.gate) this.set = s;
    } catch (err) {
      this.deps.logger?.warn(`[ml] cannot load the foundation forecast: ${(err as Error)?.message ?? err}`);
    }
  }

  current(): StoredFoundationSet | null {
    return this.set;
  }

  /** Validate, score the hindcasts (gate), store, then swap in. The previous set serves until the new one is stored. */
  async ingest(body: unknown): Promise<IngestResult> {
    if (this.ingesting) return { ok: false, status: 409, error: "ingest_in_progress" };
    this.ingesting = true;
    try {
      const now = this.deps.now();
      const v = validateUpload(body, now);
      if (!v.ok) return { ok: false, status: 400, error: "invalid_forecast", issues: v.issues };
      const u = v.upload;
      const prior = this.deps.prior();
      const gate = await evaluateGate(
        { history: this.deps.history, prior: (line, at) => prior.distribution(line, at), priorVersion: prior.version, now: this.deps.now },
        u.hindcasts,
        u.stepMinutes,
        u.quantileLevels,
      );
      const stored: StoredFoundationSet = {
        schemaVersion: 1,
        model: u.model,
        modelRevision: u.modelRevision ?? null,
        modelVersion: foundationModelVersion(u.model, u.forecast.issuedAt),
        createdAt: u.createdAt,
        receivedAt: now.toISOString(),
        stepMinutes: u.stepMinutes,
        quantileLevels: u.quantileLevels,
        forecast: u.forecast,
        gate,
      };
      if (this.deps.kv) {
        try {
          await this.deps.kv.put(FOUNDATION_KV_KEY, stored);
        } catch (err) {
          return { ok: false, status: 503, error: "store_failed", issues: [{ path: "", message: (err as Error)?.message ?? String(err) }] };
        }
      }
      this.set = stored;
      const s = summarize(stored);
      this.deps.logger?.log(`[ml] foundation forecast ${stored.modelVersion}: ${s.forecast.lines} lines, served for ${s.forecast.servedLines.length} (${s.forecast.servedLines.join(", ") || "none"})`);
      return { ok: true, set: s };
    } finally {
      this.ingesting = false;
    }
  }

  /** Does the set have a forecast for this line that covers `at` (whatever the gate said)? */
  covers(line: LineId, at: Date): boolean {
    return !!this.set && runCovers(this.set.forecast, this.set.stepMinutes, line, at.getTime());
  }

  /** Is the model what `/v1/delay-distribution` serves for (line, at)? */
  serves(line: LineId, at: Date): boolean {
    return !isShinkansenLine(line) && !!this.set?.gate.lines[line]?.useModel && this.covers(line, at);
  }

  bins(line: LineId, at: Date, empirical: readonly number[]): { probs: number[]; modelVersion: string } | null {
    if (!this.serves(line, at)) return null;
    const s = this.set!;
    const probs = binsFromRun(s.forecast, s.stepMinutes, s.quantileLevels, line, at.getTime(), empirical);
    return probs ? { probs, modelVersion: s.modelVersion } : null;
  }

  summary(): FoundationSummary | null {
    return this.set ? summarize(this.set) : null;
  }
}

function summarize(s: StoredFoundationSet): FoundationSummary {
  const { forecast, ...rest } = s;
  const lines = Object.entries(forecast.lines);
  return {
    ...rest,
    forecast: {
      issuedAt: forecast.issuedAt,
      lines: lines.length,
      steps: Math.max(0, ...lines.map(([, r]) => r?.length ?? 0)),
      servedLines: (Object.entries(s.gate.lines) as [LineId, { useModel: boolean }][]).filter(([, g]) => g.useModel).map(([l]) => l),
    },
  };
}
