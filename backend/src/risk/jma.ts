import { type FetchLike, USER_AGENT } from "../providers/types.js";
import { PREFECTURES } from "./areas.js";

/**
 * JMA weather warnings and advisories (気象警報・注意報) from the JSON behind www.jma.go.jp/bosai:
 *   https://www.jma.go.jp/bosai/warning/data/warning/<officeCode>.json
 * The files are public but undocumented: the shape below follows what the bosai pages read
 * (`reportDatetime`, `areaTypes[].areas[].warnings[] { code, status }`). Anything else, any error, or a
 * timeout gives "unknown" for that office (null), never a thrown request. Terms: docs/API.md (JMA website
 * terms of use, attribution "出典：気象庁ホームページ").
 */
export const JMA_WARNING_URL = (office: string) => `https://www.jma.go.jp/bosai/warning/data/warning/${office}.json`;

export type WarningKind = "wind" | "rain" | "snow" | "storm" | "flood";
/** 1 advisory (注意報), 2 warning (警報), 3 emergency warning (特別警報). */
export type WarningLevel = 1 | 2 | 3;

export interface WarningType {
  kind: WarningKind;
  level: WarningLevel;
  en: string;
  ja: string;
}

/** JMA warning codes that matter for trains. Others (thunder, waves, fog, dryness...) are ignored. */
export const WARNING_CODES: Record<string, WarningType> = {
  "02": { kind: "storm", level: 2, en: "Snowstorm warning", ja: "暴風雪警報" },
  "03": { kind: "rain", level: 2, en: "Heavy rain warning", ja: "大雨警報" },
  "04": { kind: "flood", level: 2, en: "Flood warning", ja: "洪水警報" },
  "05": { kind: "wind", level: 2, en: "Storm warning", ja: "暴風警報" },
  "06": { kind: "snow", level: 2, en: "Heavy snow warning", ja: "大雪警報" },
  "10": { kind: "rain", level: 1, en: "Heavy rain advisory", ja: "大雨注意報" },
  "12": { kind: "snow", level: 1, en: "Heavy snow advisory", ja: "大雪注意報" },
  "13": { kind: "storm", level: 1, en: "Wind and snow advisory", ja: "風雪注意報" },
  "15": { kind: "wind", level: 1, en: "Strong wind advisory", ja: "強風注意報" },
  "18": { kind: "flood", level: 1, en: "Flood advisory", ja: "洪水注意報" },
  "26": { kind: "snow", level: 1, en: "Snow accretion advisory", ja: "着雪注意報" },
  "32": { kind: "storm", level: 3, en: "Snowstorm emergency warning", ja: "暴風雪特別警報" },
  "33": { kind: "rain", level: 3, en: "Heavy rain emergency warning", ja: "大雨特別警報" },
  "35": { kind: "wind", level: 3, en: "Storm emergency warning", ja: "暴風特別警報" },
  "36": { kind: "snow", level: 3, en: "Heavy snow emergency warning", ja: "大雪特別警報" },
};

export interface ActiveWarning extends WarningType {
  office: string;
  code: string;
}

export interface OfficeWarnings {
  office: string;
  reportedAt: string | null;
  warnings: ActiveWarning[];
}

/** "解除" (lifted) and "発表警報・注意報はなし" (none in effect) are not active; 発表, 継続 and the up/downgrades are. */
export function isActiveStatus(status: unknown): boolean {
  if (typeof status !== "string" || !status) return false;
  return !status.includes("解除") && !status.includes("なし");
}

const obj = (v: unknown): Record<string, unknown> | null => (v && typeof v === "object" && !Array.isArray(v) ? (v as Record<string, unknown>) : null);
const arr = (v: unknown): unknown[] => (Array.isArray(v) ? v : []);

/**
 * Active train-relevant warnings in one office's file, deduplicated by code. Uses the first area type
 * (the 一次細分区域, e.g. 東京地方 / 伊豆諸島) and falls back to every area type when absent. Returns null
 * when the body is not a warning file at all.
 */
export function parseJmaWarnings(office: string, body: unknown): OfficeWarnings | null {
  const root = obj(body);
  if (!root || !Array.isArray(root.areaTypes)) return null;
  const types = arr(root.areaTypes);
  const first = obj(types[0]);
  const areaLists = first && Array.isArray(first.areas) ? [first.areas] : types.map((t) => obj(t)?.areas);
  const seen = new Map<string, ActiveWarning>();
  for (const areas of areaLists) {
    for (const a of arr(areas)) {
      for (const w of arr(obj(a)?.warnings)) {
        const wo = obj(w);
        const code = typeof wo?.code === "string" ? wo.code : null;
        if (!code || !isActiveStatus(wo?.status)) continue;
        const t = WARNING_CODES[code];
        if (t && !seen.has(code)) seen.set(code, { ...t, office, code });
      }
    }
  }
  const reportedAt = typeof root.reportDatetime === "string" && !Number.isNaN(Date.parse(root.reportDatetime)) ? new Date(root.reportDatetime).toISOString() : null;
  const warnings = [...seen.values()].sort((x, y) => y.level - x.level || x.code.localeCompare(y.code));
  return { office, reportedAt, warnings };
}

/** "Strong wind advisory (Chiba)". */
export function warningLabel(w: ActiveWarning): string {
  return `${w.en} (${PREFECTURES[w.office]?.en ?? w.office})`;
}

export interface WarningSource {
  /** Warnings per office; an office missing from the map is unknown (fetch failed). Never throws. */
  warnings(offices: string[]): Promise<Map<string, OfficeWarnings>>;
}

/** Fetches office files on demand, cached 10 min each (stale copies serve when a refresh fails). */
export class JmaWarningsClient implements WarningSource {
  private readonly cache = new Map<string, { at: number; value: OfficeWarnings }>();
  private readonly inflight = new Map<string, Promise<OfficeWarnings | null>>();
  constructor(
    private readonly fetchImpl: FetchLike = fetch,
    private readonly opts: { ttlMs?: number; timeoutMs?: number; now?: () => number; logger?: Pick<Console, "warn"> } = {},
  ) {}

  async warnings(offices: string[]): Promise<Map<string, OfficeWarnings>> {
    const out = new Map<string, OfficeWarnings>();
    const results = await Promise.all(offices.map((o) => this.office(o)));
    results.forEach((r, i) => {
      if (r) out.set(offices[i]!, r);
    });
    return out;
  }

  private office(code: string): Promise<OfficeWarnings | null> {
    const now = (this.opts.now ?? Date.now)();
    const hit = this.cache.get(code);
    if (hit && now - hit.at < (this.opts.ttlMs ?? 10 * 60_000)) return Promise.resolve(hit.value);
    let p = this.inflight.get(code);
    if (!p) {
      p = this.load(code, now).finally(() => this.inflight.delete(code));
      this.inflight.set(code, p);
    }
    return p;
  }

  private async load(code: string, now: number): Promise<OfficeWarnings | null> {
    const ctrl = new AbortController();
    const timer = setTimeout(() => ctrl.abort(), this.opts.timeoutMs ?? 5_000);
    try {
      const res = await this.fetchImpl(JMA_WARNING_URL(code), { headers: { "User-Agent": USER_AGENT, Accept: "application/json" }, signal: ctrl.signal });
      if (!res.ok) throw new Error(`HTTP ${res.status}`);
      const parsed = parseJmaWarnings(code, await res.json());
      if (!parsed) throw new Error("unexpected body");
      this.cache.set(code, { at: now, value: parsed });
      return parsed;
    } catch (err) {
      (this.opts.logger ?? console).warn(`[risk] JMA warnings ${code} unavailable: ${(err as Error)?.message ?? err}`);
      return this.cache.get(code)?.value ?? null;
    } finally {
      clearTimeout(timer);
    }
  }
}

/** Fixed warnings (tests, evals). */
export class StaticWarningSource implements WarningSource {
  constructor(private readonly byOffice: Record<string, ActiveWarning[]> = {}) {}
  async warnings(offices: string[]): Promise<Map<string, OfficeWarnings>> {
    return new Map(offices.map((o) => [o, { office: o, reportedAt: null, warnings: this.byOffice[o] ?? [] }]));
  }
}
