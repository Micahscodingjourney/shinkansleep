import { SHINKANSEN_LINES, type ShinkansenLineId as LineId } from "../types.js";
import { type ModelArtifact, type ModelArtifactStore, predictWithArtifact, predictWithParams } from "./artifact.js";
import { LINE_INDEX } from "./dataset.js";
import { lineStateAt, typhoonNoticeAt } from "./dataset.js";
import { explain } from "./explain.js";
import { featurize } from "./features.js";
import { sliceFromRows } from "./labels.js";
import { priorFeatureMeans, priorParams, priorWeights } from "./prior.js";
import { CENSORED_LINES, routePoints } from "./routePoints.js";
import { DAY_MS, HOUR_MS, MIN_MS } from "./time.js";
import { type DelayForecast, type HistoryReader, THRESHOLD_MINUTES, type ThresholdForecast } from "./types.js";
import type { WeatherClient } from "./weatherForecast.js";
import { summarizeWeather } from "./weatherSummary.js";

export const PRIOR_VERSION = "prior-v1";
export const MAX_HORIZON_H = 36;

export interface PredictorDeps {
  history: HistoryReader;
  weather: WeatherClient;
  artifacts: ModelArtifactStore;
  now: () => Date;
  logger?: Pick<Console, "warn" | "log">;
}

const r2 = (v: number) => Math.round(v * 100) / 100;

/**
 * Serves delay forecasts. Uses the latest artifact when it passed the ship gate, otherwise the heuristic
 * prior (`source: "prior"`). Never throws: any error falls back to the prior with neutral inputs.
 */
export class DelayPredictor {
  private artifact: ModelArtifact | null = null;
  private loaded = false;
  private stateCache: { at: number; slice: ReturnType<typeof sliceFromRows> } | null = null;

  constructor(private readonly deps: PredictorDeps) {}

  /** (Re)load the latest artifact from the store (startup and after retrain). */
  async reload(): Promise<ModelArtifact | null> {
    try {
      this.artifact = await this.deps.artifacts.get();
    } catch (err) {
      this.deps.logger?.warn(`[ml] cannot load model artifact: ${(err as Error)?.message ?? err}`);
    }
    this.loaded = true;
    return this.artifact;
  }

  current(): ModelArtifact | null {
    return this.artifact;
  }

  /** Model served when its gate passed; null means the prior serves. */
  serving(): ModelArtifact | null {
    return this.artifact?.shipGate.passed ? this.artifact : null;
  }

  private async recentHistory(now: Date) {
    if (this.stateCache && now.getTime() - this.stateCache.at < 60_000) return this.stateCache.slice;
    const from = new Date(now.getTime() - 7 * DAY_MS - HOUR_MS);
    // Per line: rows come oldest first, so one query over all 49 lines (stored every pass) could hit the limit
    // before reaching the latest state.
    const [lineLists, notices] = await Promise.all([
      Promise.all(SHINKANSEN_LINES.map((line) => this.deps.history.queryLines({ from, line, to: new Date(now.getTime() + 1), limit: 50_000 }))),
      this.deps.history.queryNotices({ from: new Date(now.getTime() - 48 * HOUR_MS), to: new Date(now.getTime() + 1), limit: 5_000 }),
    ]);
    const slice = sliceFromRows({ lines: lineLists.flat(), notices });
    this.stateCache = { at: now.getTime(), slice };
    return slice;
  }

  async forecast(line: LineId, departureAt: Date): Promise<DelayForecast> {
    const now = this.deps.now();
    if (!this.loaded) await this.reload();
    const t = departureAt.getTime();
    let x: Float64Array;
    try {
      const [slice, samples] = await Promise.all([this.recentHistory(now), this.deps.weather.samples()]);
      const locs = new Set(routePoints(line).map((p) => p.key));
      x = featurize({
        line,
        departureAt,
        asOf: now,
        weather: summarizeWeather(samples, t, locs),
        state: lineStateAt(slice, line, now.getTime()),
        typhoonNotice: typhoonNoticeAt(slice, line, now.getTime()),
      });
    } catch (err) {
      this.deps.logger?.warn(`[ml] forecast inputs failed for ${line}: ${(err as Error)?.message ?? err}`);
      x = featurize({ line, departureAt, asOf: now, weather: summarizeWeather([], t), state: null, typhoonNotice: false });
    }
    const lineIdx = LINE_INDEX.get(line)!;
    const model = this.serving();
    let probs;
    let w: Float64Array;
    let means: Float64Array;
    let source: DelayForecast["source"] = "prior";
    try {
      if (model) {
        probs = predictWithArtifact(model, x, lineIdx);
        w = Float64Array.from(model.w);
        means = Float64Array.from(model.featureMeans);
        source = "model";
      } else throw new Error("no model");
    } catch {
      probs = predictWithParams(priorParams(), x, lineIdx);
      w = priorWeights().w;
      means = priorFeatureMeans();
      source = "prior";
    }
    const censored = CENSORED_LINES.has(line);
    const thresholds: ThresholdForecast[] = THRESHOLD_MINUTES.map((minutes, k) => ({
      minutes,
      p: r2(probs[k]!.p),
      interval: [r2(probs[k]!.interval[0]), r2(probs[k]!.interval[1])],
      observable: !censored || minutes === 30,
    }));
    return {
      line,
      departureAt: departureAt.toISOString(),
      generatedAt: now.toISOString(),
      horizonMinutes: Math.max(0, Math.round((t - now.getTime()) / MIN_MS)),
      thresholds,
      drivers: explain(w, x, means),
      source,
      modelVersion: source === "model" ? model!.version : PRIOR_VERSION,
      trainedThrough: source === "model" ? model!.trainedThrough : null,
    };
  }
}

