import type { KeyValueStore } from "../history/kv.js";
import type { LineObservation } from "../history/types.js";
import { isShinkansenLine, LINES, type LineId, type LineStatus, type ShinkansenLineId } from "../types.js";
import { type AciReport, aciReport, type AciState, aciUpdate, aciUpperBound, ACI_TARGET_ALPHA, newAciState, recalibrateUpperTail } from "./conformal.js";
import {
  BIN_EDGES,
  binsFromThresholds,
  binUpper,
  conditionOnLive,
  coveredBy,
  intervalOfRow,
  LINE_FAMILIES,
  type LineFamily,
  lineFamily,
  roundProbabilities,
  roundUpToObservable,
  windowInterval,
  withinClassShares,
} from "./distribution.js";
import { EMPIRICAL_VERSION, EmpiricalPrior, loadOrBuildEmpirical } from "./empirical.js";
import { MAX_GAP_MIN } from "./labels.js";
import { HOUR_MS, MIN_MS } from "./time.js";
import type { DelayForecast, HistoryReader } from "./types.js";
import type { FoundationSource } from "./foundation/types.js"; // Wave 2 (forecast)

/** `GET /v1/delay-distribution` body (docs/API.md; decoded by the app's DistributionStore). */
export interface DelayDistributionResponse {
  line: LineId;
  at: string;
  bins: number[];
  probabilities: number[];
  source: "live" | "model" | "prior";
  coverage: number | null;
  modelVersion: string;
  generatedAt: string;
}

/** A live disruption conditions the distribution when `at` is within this many minutes of now. */
export const LIVE_WINDOW_MIN = 60;
/** Persistence of a disruption when no clearance curve is available: exponential with this median. Owner approved 2026-12-18. */
export const FALLBACK_CLEARANCE_MEDIAN_MIN = 45;
/** The served distribution promises coverage only after this many conformal observations for the family. */
export const MIN_ACI_OBSERVATIONS = 100;
/** Tracking: one self-forecast per line every 10 min, 30 min ahead (resolved from history 32 min after `at`). */
export const TRACK_EVERY_MS = 10 * MIN_MS;
export const TRACK_LEAD_MS = 30 * MIN_MS;
const RESOLVE_AFTER_MS = 32 * MIN_MS;
const DROP_AFTER_MS = 6 * HOUR_MS;
export const ACI_KV_KEY = "ml:aci:v1";

/** P(a disruption that has lasted `elapsedMin` still lasts `elapsedMin + deltaMin`), i.e. S(e + dt) / S(e). */
export type PersistenceFn = (line: LineId, elapsedMin: number, deltaMin: number) => number;

export const fallbackPersistence: PersistenceFn = (_line, _e, dt) => Math.exp((-Math.max(0, dt) * Math.LN2) / FALLBACK_CLEARANCE_MEDIAN_MIN);

export interface DistributionServiceDeps {
  /** Shinkansen ordinal forecast (DelayPredictor). Null: the empirical prior serves every line. */
  predictor: { forecast(line: ShinkansenLineId, at: Date): Promise<DelayForecast> } | null;
  history: HistoryReader;
  aggregator: { get(line: LineId): Promise<LineStatus> };
  kv: KeyValueStore | null;
  now: () => Date;
  /** Clearance survival (ai/survival.ts via DisruptionService); default exponential. */
  persistence?: PersistenceFn;
  logger?: Pick<Console, "log" | "warn">;
}

interface Pending {
  line: LineId;
  family: LineFamily;
  at: number;
  /** ACI upper bound (minutes), rounded up to the line's observable grid. */
  bound: number;
}

const isDisrupted = (k: string) => k === "delayed" || k === "suspended";

/**
 * Delay distributions for all 49 lines (docs/WAVE1.md section 4):
 *  - Shinkansen: the ordinal forecast (model or heuristic prior) split into six bins with the line's
 *    empirical within-class shape;
 *  - commuter lines: the empirical prior (empirical.ts);
 *  - both: the upper tail recalibrated per line family by Adaptive Conformal Inference (conformal.ts);
 *  - a line that is delayed or suspended now, with `at` within 60 min: conditioned on the live delay.
 * Never throws for a valid line: any failing input degrades to the prior.
 */
export class DelayDistributionService {
  private prior = new EmpiricalPrior(null);
  private aci: Record<LineFamily, AciState> = Object.fromEntries(LINE_FAMILIES.map((f) => [f, newAciState()])) as Record<LineFamily, AciState>;
  private pending: Pending[] = [];
  private lastIssue = 0;
  private tracking: Promise<void> | null = null;
  private refreshing: Promise<void> | null = null;
  private readonly persistence: PersistenceFn;

  constructor(private readonly deps: DistributionServiceDeps) {
    this.persistence = deps.persistence ?? fallbackPersistence;
  }

  /** Load conformal state and the empirical prior (rebuilt from history when missing or a day old). */
  async init(opts: { buildPrior?: boolean } = {}): Promise<void> {
    if (this.deps.kv) {
      try {
        const saved = await this.deps.kv.get<Record<LineFamily, AciState>>(ACI_KV_KEY);
        if (saved) for (const f of LINE_FAMILIES) if (saved[f] && Number.isFinite(saved[f].alphaT)) this.aci[f] = saved[f];
      } catch (err) {
        this.deps.logger?.warn(`[ml] cannot load conformal state: ${(err as Error)?.message ?? err}`);
      }
    }
    if (opts.buildPrior !== false) await this.refreshPrior();
  }

  /** Rebuild (or reload) the empirical prior. Concurrent callers share one run. */
  refreshPrior(force = false): Promise<void> {
    this.refreshing ??= (async () => {
      try {
        this.prior = new EmpiricalPrior(await loadOrBuildEmpirical({ history: this.deps.history, kv: this.deps.kv, now: this.deps.now, logger: this.deps.logger }, { force }));
      } catch (err) {
        this.deps.logger?.warn(`[ml] empirical prior build failed: ${(err as Error)?.message ?? err}`);
      } finally {
        this.refreshing = null;
      }
    })();
    return this.refreshing;
  }

  /** Use given counts directly (tests, eval). */
  setPrior(prior: EmpiricalPrior): void {
    this.prior = prior;
  }

  // Wave 2 (forecast): commuter lines use the foundation-model forecast (ml/foundation) where it beat the empirical
  // prior on the rolling backtest gate; get() still recalibrates it with ACI. Set by server.ts.
  foundation: FoundationSource | null = null;
  empiricalPrior(): EmpiricalPrior {
    return this.prior;
  }

  /** The forecast before conformal recalibration and live conditioning. */
  async base(line: LineId, at: Date): Promise<{ probs: number[]; source: "model" | "prior"; modelVersion: string }> {
    const empirical = this.prior.distribution(line, at);
    if (!isShinkansenLine(line) && this.foundation) {
      // Wave 2 (forecast)
      try {
        const f = this.foundation.bins(line, at, empirical);
        if (f) return { probs: f.probs, source: "model", modelVersion: f.modelVersion };
      } catch (err) {
        this.deps.logger?.warn(`[ml] foundation forecast failed for ${line}, using the empirical prior: ${(err as Error)?.message ?? err}`);
      }
    }
    if (isShinkansenLine(line) && this.deps.predictor) {
      try {
        const f = await this.deps.predictor.forecast(line, at);
        const p = (m: number) => f.thresholds.find((x) => x.minutes === m)?.p ?? NaN;
        const [p10, p15, p30] = [p(10), p(15), p(30)];
        if ([p10, p15, p30].every(Number.isFinite)) {
          return { probs: binsFromThresholds(p10, p15, p30, withinClassShares(empirical)), source: f.source, modelVersion: f.modelVersion };
        }
      } catch (err) {
        this.deps.logger?.warn(`[ml] forecast failed for ${line}, using the empirical prior: ${(err as Error)?.message ?? err}`);
      }
    }
    return { probs: empirical, source: "prior", modelVersion: EMPIRICAL_VERSION };
  }

  /** Minutes since the current disruption began, from recent history (0 when history does not show it). */
  private async elapsedMin(line: LineId, now: Date): Promise<number> {
    try {
      const rows = await this.deps.history.queryLines({ from: new Date(now.getTime() - 12 * HOUR_MS), to: new Date(now.getTime() + 1), line, limit: 2000 });
      let start: number | null = null;
      let prevT = now.getTime();
      for (let i = rows.length - 1; i >= 0; i--) {
        const t = Date.parse(rows[i]!.observedAt);
        if (!isDisrupted(rows[i]!.kind) || prevT - t > MAX_GAP_MIN * MIN_MS) break;
        start = t;
        prevT = t;
      }
      return start === null ? 0 : Math.max(0, (now.getTime() - start) / MIN_MS);
    } catch {
      return 0;
    }
  }

  async get(line: LineId, at: Date): Promise<DelayDistributionResponse> {
    const now = this.deps.now();
    const fam = lineFamily(line);
    const b = await this.base(line, at);
    const state = this.aci[fam];
    let probs = recalibrateUpperTail(b.probs, state.alphaT);
    let source: DelayDistributionResponse["source"] = b.source;
    let coverage: number | null = state.n >= MIN_ACI_OBSERVATIONS ? 1 - ACI_TARGET_ALPHA : null;
    const dtMin = (at.getTime() - now.getTime()) / MIN_MS;
    if (Math.abs(dtMin) <= LIVE_WINDOW_MIN) {
      let status: LineStatus | null = null;
      try {
        status = await this.deps.aggregator.get(line);
      } catch {
        status = null;
      }
      if (status && isDisrupted(status.kind)) {
        const iv = intervalOfRow(line, status);
        if (iv) {
          const e = await this.elapsedMin(line, now);
          const pStay = dtMin <= 0 ? 1 : this.persistence(line, e, dtMin);
          probs = conditionOnLive(probs, iv.lo, Number.isFinite(pStay) ? pStay : 1);
          source = "live";
          coverage = null;
        }
      }
    }
    return {
      line,
      at: at.toISOString(),
      bins: [...BIN_EDGES],
      probabilities: roundProbabilities(probs),
      source,
      coverage,
      modelVersion: source === "live" ? `${b.modelVersion}+live` : b.modelVersion,
      generatedAt: now.toISOString(),
    };
  }

  /**
   * Conformal tracking, called after each history pass: resolve due self-forecasts against what history
   * observed (one ACI step per determinable observation), then issue new ones every 10 min. A forecast that
   * would be live-conditioned is not tracked (the guarantee covers the model/prior path).
   */
  track(): Promise<void> {
    this.tracking ??= this.trackOnce().finally(() => {
      this.tracking = null;
    });
    return this.tracking;
  }

  private async trackOnce(): Promise<void> {
    const now = this.deps.now().getTime();
    await this.resolve(now);
    if (now - this.lastIssue < TRACK_EVERY_MS) return;
    this.lastIssue = now;
    const at = new Date(now + TRACK_LEAD_MS);
    for (const line of LINES) {
      try {
        const status = await this.deps.aggregator.get(line);
        if (isDisrupted(status.kind)) continue;
        const fam = lineFamily(line);
        const b = await this.base(line, at);
        const bound = roundUpToObservable(line, aciUpperBound(b.probs, this.aci[fam].alphaT, binUpper));
        this.pending.push({ line, family: fam, at: at.getTime(), bound });
      } catch (err) {
        this.deps.logger?.warn(`[ml] conformal issue failed for ${line}: ${(err as Error)?.message ?? err}`);
      }
    }
  }

  private async resolve(now: number): Promise<void> {
    this.pending = this.pending.filter((p) => now - p.at < DROP_AFTER_MS);
    const due = this.pending.filter((p) => p.at + RESOLVE_AFTER_MS <= now);
    if (!due.length) return;
    const from = Math.min(...due.map((p) => p.at)) - (MAX_GAP_MIN + 10) * MIN_MS;
    const to = Math.max(...due.map((p) => p.at)) + 31 * MIN_MS;
    let rows: LineObservation[];
    try {
      rows = await this.deps.history.queryLines({ from: new Date(from), to: new Date(to), limit: 200_000 });
    } catch (err) {
      this.deps.logger?.warn(`[ml] conformal resolve failed: ${(err as Error)?.message ?? err}`);
      return;
    }
    const byLine = new Map<LineId, { t: number; row: LineObservation }[]>();
    for (const r of rows) {
      const list = byLine.get(r.line) ?? [];
      list.push({ t: Date.parse(r.observedAt), row: r });
      byLine.set(r.line, list);
    }
    let updated = false;
    for (const p of due.sort((a, b) => a.at - b.at)) {
      const iv = windowInterval(p.line, byLine.get(p.line) ?? [], p.at);
      const c = iv ? coveredBy(iv, p.bound) : null;
      if (c === null) continue;
      this.aci[p.family] = aciUpdate(this.aci[p.family], c ? 0 : 1);
      updated = true;
    }
    const dueSet = new Set(due);
    this.pending = this.pending.filter((p) => !dueSet.has(p));
    if (updated && this.deps.kv) await this.deps.kv.put(ACI_KV_KEY, this.aci).catch((err) => this.deps.logger?.warn(`[ml] cannot store conformal state: ${(err as Error)?.message ?? err}`));
  }

  /** For /v1/admin/model. */
  report(): { conformal: Record<LineFamily, AciReport>; pending: number; empirical: { version: string; builtAt: string | null; windows: number; cells: number } } {
    return {
      conformal: Object.fromEntries(LINE_FAMILIES.map((f) => [f, aciReport(this.aci[f])])) as Record<LineFamily, AciReport>,
      pending: this.pending.length,
      empirical: {
        version: EMPIRICAL_VERSION,
        builtAt: this.prior.counts?.builtAt ?? null,
        windows: this.prior.counts?.windows ?? 0,
        cells: Object.keys(this.prior.counts?.cells ?? {}).length,
      },
    };
  }

  /** Current ACI state (tests). */
  aciState(f: LineFamily): AciState {
    return this.aci[f];
  }
}
