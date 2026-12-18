import { type FetchLike, USER_AGENT } from "../providers/types.js";

/**
 * Recent earthquakes from the P2P地震情報 JSON API v2 (https://www.p2pquake.net/develop/json_api_v2/),
 * code 551 = JMA earthquake information (震度速報 / 震源・震度情報), relayed from JMA. After a quake of
 * shindo 4 or more, JR and most Tokyo operators stop trains in the area for track inspection, so a recent
 * strong quake on a line's prefectures flags "likely held for inspection".
 *
 * This is NOT an earthquake early warning: EEW (緊急地震速報) needs a licensed delivery service, and these
 * reports arrive minutes after the shaking. Terms and limits: docs/API.md. Never throws.
 */
export const P2P_QUAKE_URL = "https://api.p2pquake.net/v2/history?codes=551&limit=50";

/** A quake this recent (before `at`) counts: inspections usually end within an hour or two. */
export const QUAKE_WINDOW_MS = 2 * 3_600_000;
/** P2P scale for shindo 4 (10 = 1, 20 = 2, 30 = 3, 40 = 4, 45 = 5-, 50 = 5+, 55 = 6-, 60 = 6+, 70 = 7). */
export const SHINDO_4_SCALE = 40;

export interface QuakePoint {
  pref: string;
  scale: number;
}

export interface QuakeReport {
  /** Origin time, ISO UTC. */
  at: string;
  /** Hypocentre name as JMA gives it (Japanese), or "" when not yet known. */
  epicenter: string;
  magnitude: number | null;
  /** Largest scale anywhere (P2P units, -1 unknown). */
  maxScale: number;
  points: QuakePoint[];
}

/** The `quake` field of /v1/risk. */
export interface QuakeFlag {
  /** JMA shindo in the line's prefectures: "4", "5-", "5+", "6-", "6+", "7". */
  maxShindo: string;
  epicenter: string;
  at: string;
}

export function shindoLabel(scale: number): string | null {
  if (scale >= 70) return "7";
  if (scale >= 60) return "6+";
  if (scale >= 55) return "6-";
  if (scale >= 50) return "5+";
  if (scale >= 45) return "5-";
  if (scale >= 40) return "4";
  if (scale >= 30) return "3";
  if (scale >= 20) return "2";
  if (scale >= 10) return "1";
  return null;
}

/** "2026/12/18 09:55:00" (JST, optional milliseconds) to ISO UTC. */
export function p2pTimeToIso(t: unknown): string | null {
  if (typeof t !== "string") return null;
  const m = /^(\d{4})\/(\d{2})\/(\d{2}) (\d{2}):(\d{2}):(\d{2})(\.\d+)?$/.exec(t.trim());
  if (!m) return null;
  const d = new Date(`${m[1]}-${m[2]}-${m[3]}T${m[4]}:${m[5]}:${m[6]}${m[7] ?? ""}+09:00`);
  return Number.isNaN(d.getTime()) ? null : d.toISOString();
}

const obj = (v: unknown): Record<string, unknown> | null => (v && typeof v === "object" && !Array.isArray(v) ? (v as Record<string, unknown>) : null);
const num = (v: unknown): number | null => (typeof v === "number" && Number.isFinite(v) ? v : null);

/**
 * Parse the history array. Several reports of the same quake (速報, then 詳細) merge into one, keeping
 * every point's largest scale. Entries without a usable origin time are skipped; a non-array body gives [].
 */
export function parseP2PQuakes(body: unknown): QuakeReport[] {
  if (!Array.isArray(body)) return [];
  const byKey = new Map<string, QuakeReport>();
  for (const item of body) {
    const it = obj(item);
    if (!it || (it.code !== undefined && it.code !== 551)) continue;
    const eq = obj(it.earthquake);
    const at = p2pTimeToIso(eq?.time);
    if (!eq || !at) continue;
    const hypo = obj(eq.hypocenter);
    const epicenter = typeof hypo?.name === "string" ? hypo.name : "";
    const magnitude = num(hypo?.magnitude);
    const points: QuakePoint[] = [];
    if (Array.isArray(it.points)) {
      for (const p of it.points) {
        const po = obj(p);
        const scale = num(po?.scale);
        if (typeof po?.pref === "string" && scale !== null) points.push({ pref: po.pref, scale });
      }
    }
    const maxScale = Math.max(num(eq.maxScale) ?? -1, ...points.map((p) => p.scale));
    const prev = byKey.get(at);
    if (!prev) {
      byKey.set(at, { at, epicenter, magnitude: magnitude !== null && magnitude >= 0 ? magnitude : null, maxScale, points });
    } else {
      prev.maxScale = Math.max(prev.maxScale, maxScale);
      if (!prev.epicenter && epicenter) prev.epicenter = epicenter;
      if (prev.magnitude === null && magnitude !== null && magnitude >= 0) prev.magnitude = magnitude;
      prev.points.push(...points);
    }
  }
  return [...byKey.values()].sort((a, b) => b.at.localeCompare(a.at));
}

/**
 * The strongest quake of shindo 4+ observed in `prefs` (P2P prefecture names) with origin time in
 * [at - 2 h, min(at, now)]. Null when none.
 */
export function quakeFlagFor(quakes: QuakeReport[], prefs: string[], at: Date, now: Date): QuakeFlag | null {
  const hi = Math.min(at.getTime(), now.getTime());
  const lo = at.getTime() - QUAKE_WINDOW_MS;
  let best: { scale: number; q: QuakeReport } | null = null;
  for (const q of quakes) {
    const t = Date.parse(q.at);
    if (t < lo || t > hi) continue;
    const scale = Math.max(-1, ...q.points.filter((p) => prefs.includes(p.pref)).map((p) => p.scale));
    if (scale >= SHINDO_4_SCALE && (!best || scale > best.scale)) best = { scale, q };
  }
  if (!best) return null;
  return { maxShindo: shindoLabel(best.scale)!, epicenter: best.q.epicenter, at: best.q.at };
}

export interface QuakeSource {
  /** Recent quakes, newest first; [] when unavailable. Never throws. */
  recent(): Promise<QuakeReport[]>;
}

/** P2P地震情報 client, cached 60 s (the API asks clients to keep request rates low). */
export class P2PQuakeClient implements QuakeSource {
  private cache: { at: number; value: QuakeReport[] } | null = null;
  private inflight: Promise<QuakeReport[]> | null = null;
  constructor(
    private readonly fetchImpl: FetchLike = fetch,
    private readonly opts: { ttlMs?: number; timeoutMs?: number; now?: () => number; logger?: Pick<Console, "warn"> } = {},
  ) {}

  recent(): Promise<QuakeReport[]> {
    const now = (this.opts.now ?? Date.now)();
    if (this.cache && now - this.cache.at < (this.opts.ttlMs ?? 60_000)) return Promise.resolve(this.cache.value);
    this.inflight ??= this.load(now).finally(() => {
      this.inflight = null;
    });
    return this.inflight;
  }

  private async load(now: number): Promise<QuakeReport[]> {
    const ctrl = new AbortController();
    const timer = setTimeout(() => ctrl.abort(), this.opts.timeoutMs ?? 5_000);
    try {
      const res = await this.fetchImpl(P2P_QUAKE_URL, { headers: { "User-Agent": USER_AGENT, Accept: "application/json" }, signal: ctrl.signal });
      if (!res.ok) throw new Error(`HTTP ${res.status}`);
      const value = parseP2PQuakes(await res.json());
      this.cache = { at: now, value };
      return value;
    } catch (err) {
      (this.opts.logger ?? console).warn(`[risk] P2P quake feed unavailable: ${(err as Error)?.message ?? err}`);
      return this.cache?.value ?? [];
    } finally {
      clearTimeout(timer);
    }
  }
}

export class StaticQuakeSource implements QuakeSource {
  constructor(private readonly list: QuakeReport[] = []) {}
  async recent() {
    return this.list;
  }
}
