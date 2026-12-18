import type { KeyValueStore } from "../history/kv.js";
import { type AciReport, aciReport, type AciState, aciUpdate, ACI_TARGET_ALPHA, effectiveAlpha, newAciState, recalibrateUpperTail } from "../ml/conformal.js";
import type { HistoryReader } from "../ml/types.js";
import type { WeatherClient } from "../ml/weatherForecast.js";
import { LINES, type LineId } from "../types.js";
import { LINE_PREFECTURES, PREFECTURES, prefecturesOf, riskPointKeys } from "./areas.js";
import { buildRiskWindows } from "./dataset.js";
import { type ActiveWarning, type WarningSource, warningLabel } from "./jma.js";
import { features, FEATURE_NAMES, fitRiskModel, LEVEL_MEDIUM, predict, PRIOR_MODEL, riskLevel, type RiskLevel, type RiskModel } from "./model.js";
import { type QuakeFlag, quakeFlagFor, type QuakeSource } from "./quake.js";
import { LINE_THRESHOLDS } from "./thresholds.js";
import { type WindowWeather, windowWeather } from "./weather.js";

/** `GET /v1/risk/:line` body (docs/API.md, decoded by the app's RiskClient). */
export interface RiskResponse {
  line: LineId;
  at: string;
  p: number;
  level: RiskLevel;
  drivers: { text: string; textJa: string }[];
  warnings: string[];
  quake: QuakeFlag | null;
  generatedAt: string;
  /** Additive (docs/WAVE2.md §4): where the coefficients came from, and the forecast maxima behind `p`. */
  source: "model" | "prior";
  modelVersion: string;
  weather: WindowWeather;
}

/** The risk covers the 12 h starting at `at`. */
export const RISK_WINDOW_MS = 12 * 3_600_000;
/** Warnings describe the coming day at most: they count only when `at` is within this of now. */
export const WARNINGS_HORIZON_MS = 24 * 3_600_000;
export const MODEL_KV_KEY = "risk:model:v1";
export const ACI_KV_KEY = "risk:aci:v1";
/**
 * Label-conditional (Mondrian) ACI on the event windows: target 90% of suspensions / 30+ min disruptions
 * flagged at least "medium" beforehand. gamma 0.02: events are rare, so adapt faster than the
 * distribution tracker's 0.005 (Gibbs & Candès 2021 allow any gamma; the bound is (alpha+gamma)/(gamma n)).
 */
export const RISK_ACI_GAMMA = 0.02;
/** Self-forecasts for tracking: one per line per hour, resolved after the window plus 15 min. */
export const TRACK_EVERY_MS = 3_600_000;
const RESOLVE_AFTER_MS = RISK_WINDOW_MS + 15 * 60_000;
const DROP_AFTER_MS = RISK_WINDOW_MS + 6 * 3_600_000;
const MAX_PENDING = 3_000;

interface Pending {
  line: LineId;
  at: number;
  /** Served p at prediction time. */
  p: number;
}

interface AciStore {
  state: AciState;
  pending: Pending[];
}

export interface RiskServiceDeps {
  warnings: WarningSource;
  quakes: QuakeSource;
  weather: WeatherClient;
  history: Pick<HistoryReader, "iterate" | "queryLines"> | null;
  kv: KeyValueStore | null;
  now: () => Date;
  logger?: Pick<Console, "log" | "warn">;
}

const r2 = (v: number) => Math.round(v * 100) / 100;
const jstClock = (iso: string) => new Date(Date.parse(iso) + 9 * 3_600_000).toISOString().slice(11, 16);

/** p' = 1 - (1 - p)^lambda via the six-bin tail map of ml/conformal.ts: [1-p, 0, 0, 0, 0, p]. */
export function recalibrateRisk(p: number, alphaT: number): number {
  // Fail safe: the recalibration may only raise the risk (alpha_t below the target), never lower it.
  const a = Math.min(alphaT, ACI_TARGET_ALPHA);
  return recalibrateUpperTail([1 - p, 0, 0, 0, 0, p], a)[5]!;
}

export class RiskService {
  private model: RiskModel = PRIOR_MODEL;
  private aci: AciState = newAciState(ACI_TARGET_ALPHA, RISK_ACI_GAMMA);
  private pending: Pending[] = [];
  private lastTrackAt = 0;
  private loaded: Promise<void> | null = null;
  private fitting: Promise<RiskModel> | null = null;
  private tracking: Promise<void> | null = null;

  constructor(private readonly deps: RiskServiceDeps) {}

  /** Loads the stored model and ACI state (idempotent). */
  init(): Promise<void> {
    this.loaded ??= (async () => {
      if (!this.deps.kv) return;
      try {
        const m = await this.deps.kv.get<RiskModel>(MODEL_KV_KEY);
        if (m && Array.isArray(m.w) && m.w.length === FEATURE_NAMES.length && m.w.every(Number.isFinite)) this.model = m;
        const a = await this.deps.kv.get<AciStore>(ACI_KV_KEY);
        if (a?.state && Number.isFinite(a.state.alphaT)) this.aci = a.state;
        if (Array.isArray(a?.pending)) this.pending = a.pending.slice(-MAX_PENDING);
      } catch (err) {
        this.deps.logger?.warn(`[risk] cannot load stored state: ${(err as Error)?.message ?? err}`);
      }
    })();
    return this.loaded;
  }

  current(): RiskModel {
    return this.model;
  }

  report(): { model: Omit<RiskModel, "w"> & { w: Record<string, number> }; conformal: AciReport; pending: number } {
    const { w, ...meta } = this.model;
    return {
      model: { ...meta, w: Object.fromEntries(FEATURE_NAMES.map((f, i) => [f, Math.round(w[i]! * 1e4) / 1e4])) },
      conformal: aciReport(this.aci),
      pending: this.pending.length,
    };
  }

  async get(line: LineId, at: Date): Promise<RiskResponse> {
    await this.init();
    const now = this.deps.now();
    const t = LINE_THRESHOLDS[line];
    const offices = LINE_PREFECTURES[line];
    const useWarnings = at.getTime() - now.getTime() <= WARNINGS_HORIZON_MS;
    const [samples, warnMap, quakes] = await Promise.all([
      this.deps.weather.samples(),
      useWarnings ? this.deps.warnings.warnings(offices) : Promise.resolve(new Map()),
      this.deps.quakes.recent(),
    ]);
    const wx = windowWeather(samples, riskPointKeys(line), at.getTime(), at.getTime() + RISK_WINDOW_MS);
    const active: ActiveWarning[] = [];
    for (const o of offices) for (const w of warnMap.get(o)?.warnings ?? []) active.push(w);
    active.sort((a, b) => b.level - a.level);
    const warningLevel = active.reduce((m, w) => Math.max(m, w.level), 0);
    const quake = quakeFlagFor(quakes, prefecturesOf(line).map((p) => p.quakePref), at, now);
    const x = features({ gustMs: wx.gustMaxMs, rainMmH: wx.rainMaxMmH, snowCmH: wx.snowMaxCmH, warningLevel, quake: !!quake }, t);
    const p = r2(recalibrateRisk(predict(this.model, x), effectiveAlpha(this.aci)));
    return {
      line,
      at: at.toISOString(),
      p,
      level: riskLevel(p),
      drivers: drivers(this.model, x, { wx, t, top: active[0] ?? null, quake, weatherKnown: samples.length > 0 }),
      warnings: [...new Set(active.map(warningLabel))].slice(0, 6),
      quake,
      generatedAt: now.toISOString(),
      source: this.model.source,
      modelVersion: this.model.version,
      weather: wx,
    };
  }

  /** Refit when the stored fit is missing or older than `maxAgeMs` (boot: Render restarts often). */
  async refitIfStale(days = 120, maxAgeMs = 20 * 3_600_000): Promise<RiskModel> {
    await this.init();
    const at = this.model.fittedAt ? Date.parse(this.model.fittedAt) : NaN;
    if (Number.isFinite(at) && this.deps.now().getTime() - at < maxAgeMs) return this.model;
    return this.refit(days);
  }

  /** Fit on the last `days` of history; stores the result (prior when the gate fails). */
  refit(days = 120): Promise<RiskModel> {
    this.fitting ??= (async () => {
      if (!this.deps.history) return this.model;
      const now = this.deps.now();
      const from = new Date(now.getTime() - days * 86_400_000);
      const rows = await buildRiskWindows(this.deps.history, from, now);
      const m = fitRiskModel(rows, now);
      this.model = m;
      this.deps.logger?.log(`[risk] fit on ${rows.length} windows: ${m.version} (${m.fit?.reasons.join("; ") ?? "prior"})`);
      if (this.deps.kv) await this.deps.kv.put(MODEL_KV_KEY, m).catch((err) => this.deps.logger?.warn(`[risk] cannot store model: ${(err as Error)?.message ?? err}`));
      return m;
    })().finally(() => {
      this.fitting = null;
    });
    return this.fitting;
  }

  /**
   * Conformal tracking: once an hour, serve a forecast for every line from now; resolve forecasts whose
   * 12 h window has passed against the history. Only event windows update the state (label-conditional
   * ACI): a disruption that was served below "medium" is a miss and fattens future risks.
   */
  track(): Promise<void> {
    this.tracking ??= this.trackOnce().finally(() => {
      this.tracking = null;
    });
    return this.tracking;
  }

  private async trackOnce(): Promise<void> {
    await this.init();
    const history = this.deps.history;
    if (!history) return;
    const now = this.deps.now().getTime();
    let changed = false;
    const keep: Pending[] = [];
    for (const pd of this.pending) {
      if (now < pd.at + RESOLVE_AFTER_MS) {
        keep.push(pd);
        continue;
      }
      if (now > pd.at + DROP_AFTER_MS) {
        changed = true;
        continue;
      }
      try {
        const rows = await history.queryLines({ from: new Date(pd.at), to: new Date(pd.at + RISK_WINDOW_MS), line: pd.line, limit: 5_000 });
        changed = true;
        if (!rows.length) continue;
        const event = rows.some((r) => r.kind === "suspended" || (r.delayMinutes ?? 0) >= 30);
        if (event) this.aci = aciUpdate(this.aci, pd.p < LEVEL_MEDIUM ? 1 : 0);
      } catch {
        keep.push(pd);
      }
    }
    this.pending = keep;
    if (now - this.lastTrackAt >= TRACK_EVERY_MS) {
      this.lastTrackAt = now;
      for (const line of LINES) {
        try {
          const r = await this.get(line, new Date(now));
          this.pending.push({ line, at: now, p: r.p });
        } catch {
          /* skip this line this hour */
        }
      }
      this.pending = this.pending.slice(-MAX_PENDING);
      changed = true;
    }
    if (changed && this.deps.kv) {
      await this.deps.kv.put(ACI_KV_KEY, { state: this.aci, pending: this.pending } satisfies AciStore).catch((err) => this.deps.logger?.warn(`[risk] cannot store conformal state: ${(err as Error)?.message ?? err}`));
    }
  }

  aciState(): AciState {
    return this.aci;
  }
}

interface DriverContext {
  wx: WindowWeather;
  t: (typeof LINE_THRESHOLDS)[LineId];
  top: ActiveWarning | null;
  quake: QuakeFlag | null;
  weatherKnown: boolean;
}

/** Up to three reasons, strongest first, each built from numbers in the response (never model text). */
export function drivers(m: RiskModel, x: readonly number[], c: DriverContext): { text: string; textJa: string }[] {
  const contrib = (name: (typeof FEATURE_NAMES)[number]) => {
    const i = FEATURE_NAMES.indexOf(name);
    return m.w[i]! * x[i]!;
  };
  const items: { v: number; text: string; textJa: string }[] = [];
  const wind = contrib("wind") + contrib("exposedWind");
  if (wind > 0.3 && c.wx.gustMaxMs !== null) {
    const g = Math.round(c.wx.gustMaxMs);
    items.push({
      v: wind,
      text: `Gusts up to ${g} m/s forecast (trains slow at ${c.t.windSlowMs} m/s and stop at ${c.t.windStopMs} m/s)`,
      textJa: `最大瞬間風速${g}m/sの予報（${c.t.windSlowMs}m/sで徐行、${c.t.windStopMs}m/sで運転見合わせ）`,
    });
  }
  if (contrib("rain") > 0.3 && c.wx.rainMaxMmH !== null) {
    const r = Math.round(c.wx.rainMaxMmH);
    items.push({ v: contrib("rain"), text: `Rain up to ${r} mm/h forecast (service is regulated from about ${c.t.rainStopMmH} mm/h)`, textJa: `1時間に最大${r}mmの雨の予報（${c.t.rainStopMmH}mm前後から運転規制）` });
  }
  if (contrib("snow") > 0.3 && c.wx.snowMaxCmH !== null) {
    const s = Math.round(c.wx.snowMaxCmH * 10) / 10;
    items.push({ v: contrib("snow"), text: `Snow up to ${s} cm/h forecast`, textJa: `1時間に最大${s}cmの降雪の予報` });
  }
  if (contrib("warning") > 0.3 && c.top) {
    const pref = PREFECTURES[c.top.office];
    items.push({ v: contrib("warning"), text: `JMA ${c.top.en.toLowerCase()} in effect (${pref?.en ?? c.top.office})`, textJa: `気象庁の${c.top.ja}が発表中（${pref?.ja ?? c.top.office}）` });
  }
  if (contrib("quake") > 0.3 && c.quake) {
    const clock = jstClock(c.quake.at);
    const where = c.quake.epicenter ? ` (${c.quake.epicenter})` : "";
    const whereJa = c.quake.epicenter ? `（${c.quake.epicenter}）` : "";
    items.push({
      v: contrib("quake"),
      text: `Shindo ${c.quake.maxShindo} earthquake at ${clock}${where}: trains are likely held for track inspection`,
      textJa: `${clock}に震度${c.quake.maxShindo.replace("-", "弱").replace("+", "強")}の地震${whereJa}：点検のため運転見合わせの可能性`,
    });
  }
  items.sort((a, b) => b.v - a.v);
  const out = items.slice(0, 3).map(({ text, textJa }) => ({ text, textJa }));
  if (!c.weatherKnown) out.push({ text: "No weather forecast available right now: this risk uses warnings and quakes only", textJa: "天気予報を取得できないため、警報と地震のみで判定しています" });
  return out;
}
