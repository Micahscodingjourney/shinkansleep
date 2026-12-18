/**
 * ODPT ingestion for the seat model (docs/WAVE2.md §6): `odpt:Railway` (station order, directions),
 * `odpt:PassengerSurvey` (yearly station counts) and `odpt:StationFacility` (where each car stops
 * relative to exits, stairs, lifts and transfers) for Tokyo Metro and Toei.
 *
 * Parsers follow the published ODPT API v4 schema and were written against hand-made fixtures
 * (`test/fixtures/odpt-seats/`): the dev container cannot reach odpt.org. Everything fails soft:
 * malformed items are skipped, a failed fetch keeps the last good data (or none).
 */
import { railwayToLine } from "../providers/odpt.js";
import { type FetchLike, USER_AGENT } from "../providers/types.js";
import { SUBWAY_LINES, type LineId } from "../types.js";
import type { LineSeatData, LineStation, PlatformSpot } from "./types.js";

export const ODPT_API = "https://api.odpt.org/api/v4";
export const ODPT_PUBLIC_API = "https://api-public.odpt.org/api/v4";
/** Operators whose survey and facility data the model uses. */
export const SEAT_OPERATORS = ["TokyoMetro", "Toei"] as const;
export const SEAT_DATA_TYPES = ["Railway", "PassengerSurvey", "StationFacility"] as const;
export type SeatDataType = (typeof SEAT_DATA_TYPES)[number];
/** Cars per train when no facility row says otherwise. */
export const DEFAULT_CARS = 10;

type MultiLang = string | { en?: string; ja?: string } | undefined;
type Obj = Record<string, unknown>;
const isObj = (v: unknown): v is Obj => typeof v === "object" && v !== null && !Array.isArray(v);
const str = (v: unknown): string | null => (typeof v === "string" && v.trim() ? v.trim() : null);
const strs = (v: unknown): string[] => (Array.isArray(v) ? v.map(str).filter((s): s is string => s !== null) : []);
const int = (v: unknown): number | null => (typeof v === "number" && Number.isInteger(v) ? v : typeof v === "string" && /^\d+$/.test(v) ? Number(v) : null);

/**
 * Station names → one key, so the app's catalog ids ("monzen-nakacho", "Shin-Ōsaka · 新大阪"),
 * ODPT ids ("odpt.Station:TokyoMetro.Tozai.MonzenNakacho") and English titles meet.
 * ASCII names: lowercase letters and digits only, macrons folded. Names without Latin letters
 * (kanji) are kept as trimmed text.
 */
export function stationKey(name: string): string {
  const head = name.split("·")[0]!.trim();
  const ascii = head
    .normalize("NFD")
    .replace(/[\u0300-\u036f]/g, "")
    .toLowerCase()
    .replace(/[^a-z0-9]/g, "");
  return ascii || head;
}

/** Last dotted segment of an ODPT id: "odpt.Station:TokyoMetro.Tozai.Otemachi" → "Otemachi". */
export function lastSegment(id: string): string {
  const afterColon = id.includes(":") ? id.slice(id.indexOf(":") + 1) : id;
  const parts = afterColon.split(".");
  return parts[parts.length - 1] ?? afterColon;
}

function pick(v: MultiLang): { en: string | null; ja: string | null } {
  if (typeof v === "string") return { en: v, ja: null };
  if (!isObj(v)) return { en: null, ja: null };
  return { en: str(v.en), ja: str(v.ja) };
}

/** Railway line name for notes: "odpt.Railway:TokyoMetro.Hanzomon" → "Hanzomon". */
export function railwayName(id: string): string {
  return lastSegment(id).replace(/([a-z])([A-Z])/g, "$1 $2");
}

export interface ParsedRailway {
  line: LineId;
  railway: string;
  stations: LineStation[];
  ascending: string | null;
  descending: string | null;
  /** Japanese title → station key, for kanji queries. */
  aliases: Record<string, string>;
}

/** `odpt:Railway` items → subway lines we serve (branches skipped: the main line wins). */
export function parseRailways(items: unknown): ParsedRailway[] {
  if (!Array.isArray(items)) return [];
  const out = new Map<LineId, ParsedRailway>();
  for (const raw of items) {
    if (!isObj(raw)) continue;
    const railway = str(raw["owl:sameAs"]);
    if (!railway || /branch/i.test(railway)) continue;
    const line = railwayToLine(railway);
    if (!line || !(SUBWAY_LINES as readonly string[]).includes(line) || out.has(line)) continue;
    const order = Array.isArray(raw["odpt:stationOrder"]) ? raw["odpt:stationOrder"].filter(isObj) : [];
    const sorted = order
      .map((o, i) => ({ o, index: int(o["odpt:index"]) ?? i + 1 }))
      .sort((a, b) => a.index - b.index);
    const stations: LineStation[] = [];
    const aliases: Record<string, string> = {};
    for (const { o } of sorted) {
      const id = str(o["odpt:station"]);
      const title = pick(o["odpt:stationTitle"] as MultiLang);
      const name = title.en ?? (id ? lastSegment(id) : null);
      if (!name) continue;
      const key = stationKey(id ? lastSegment(id) : name);
      if (stations.some((s) => s.key === key)) continue;
      stations.push({ key, odptId: id, name });
      const enKey = stationKey(name);
      if (enKey !== key) aliases[enKey] = key;
      if (title.ja) aliases[title.ja] = key;
    }
    if (stations.length < 2) continue;
    out.set(line, {
      line,
      railway,
      stations,
      ascending: str(raw["odpt:ascendingRailDirection"]),
      descending: str(raw["odpt:descendingRailDirection"]),
      aliases,
    });
  }
  return [...out.values()];
}

/** `odpt:PassengerSurvey` → daily journeys per station key (latest survey year wins). */
export function parsePassengerSurveys(items: unknown): Record<string, number> {
  const best = new Map<string, { year: number; journeys: number }>();
  if (!Array.isArray(items)) return {};
  for (const raw of items) {
    if (!isObj(raw)) continue;
    const stations = strs(raw["odpt:station"]);
    const objects = Array.isArray(raw["odpt:passengerSurveyObject"]) ? raw["odpt:passengerSurveyObject"].filter(isObj) : [];
    let latest: { year: number; journeys: number } | null = null;
    for (const o of objects) {
      const year = int(o["odpt:surveyYear"]);
      const journeys = typeof o["odpt:passengerJourneys"] === "number" ? (o["odpt:passengerJourneys"] as number) : null;
      if (year === null || journeys === null || !(journeys >= 0) || !Number.isFinite(journeys)) continue;
      if (!latest || year > latest.year) latest = { year, journeys };
    }
    if (!latest) continue;
    // Surveys without alighting counted are boardings only: double them to match the others.
    const journeys = raw["odpt:includeAlighting"] === false ? latest.journeys * 2 : latest.journeys;
    for (const s of stations) {
      const key = stationKey(lastSegment(s));
      const prev = best.get(key);
      if (!prev || latest.year > prev.year || (latest.year === prev.year && journeys > prev.journeys)) best.set(key, { year: latest.year, journeys });
    }
  }
  return Object.fromEntries([...best].map(([k, v]) => [k, v.journeys]));
}

/** `odpt:StationFacility` → platform spots for the subway lines we serve. */
export function parseStationFacilities(items: unknown): PlatformSpot[] {
  if (!Array.isArray(items)) return [];
  const spots: PlatformSpot[] = [];
  for (const raw of items) {
    if (!isObj(raw)) continue;
    const id = str(raw["owl:sameAs"]);
    if (!id) continue;
    const station = stationKey(lastSegment(id));
    const platforms = Array.isArray(raw["odpt:platformInformation"]) ? raw["odpt:platformInformation"].filter(isObj) : [];
    for (const p of platforms) {
      const railway = str(p["odpt:railway"]);
      const line = railway ? railwayToLine(railway) : null;
      const car = int(p["odpt:carNumber"]);
      if (!line || car === null || car < 1 || car > 20) continue;
      const composition = int(p["odpt:carComposition"]);
      const transfers = (Array.isArray(p["odpt:transferInformation"]) ? p["odpt:transferInformation"].filter(isObj) : [])
        .map((t) => str(t["odpt:railway"]))
        .filter((r): r is string => r !== null)
        .map(railwayName);
      spots.push({
        station,
        line,
        direction: str(p["odpt:railDirection"]),
        car,
        carComposition: composition !== null && composition >= 1 && composition <= 20 ? composition : null,
        exits: strs(p["odpt:surroundingArea"]),
        transfers: [...new Set(transfers)],
        facilities: strs(p["odpt:barrierfreeFacility"]).length,
      });
    }
  }
  return spots;
}

/** Joins the three datasets into per-line model inputs. Lines without a station order are skipped. */
export function buildLineSeatData(railways: unknown, surveys: unknown, facilities: unknown): { lines: Map<LineId, LineSeatData>; aliases: Map<LineId, Record<string, string>> } {
  const journeys = parsePassengerSurveys(surveys);
  const spots = parseStationFacilities(facilities);
  const lines = new Map<LineId, LineSeatData>();
  const aliases = new Map<LineId, Record<string, string>>();
  for (const r of parseRailways(railways)) {
    const keys = new Set(r.stations.map((s) => s.key));
    const lineSpots = spots.filter((s) => s.line === r.line && keys.has(s.station));
    const composition = Math.max(0, ...lineSpots.map((s) => s.carComposition ?? 0), ...lineSpots.map((s) => s.car));
    lines.set(r.line, {
      line: r.line,
      stations: r.stations,
      ascending: r.ascending,
      descending: r.descending,
      journeys: Object.fromEntries(r.stations.filter((s) => journeys[s.key] !== undefined).map((s) => [s.key, journeys[s.key]!])),
      spots: lineSpots,
      cars: composition > 0 ? composition : DEFAULT_CARS,
    });
    aliases.set(r.line, r.aliases);
  }
  return { lines, aliases };
}

export interface OdptSeatSourceOptions {
  consumerKey: string | null;
  fetchImpl?: FetchLike;
  now?: () => number;
  /** Refetch after this long (default 24 h; the survey is yearly, facilities change rarely). */
  ttlMs?: number;
  /** After a failure, wait this long before trying again (default 30 min). */
  retryMs?: number;
  timeoutMs?: number;
  logger?: Pick<Console, "warn">;
}

/**
 * Fetches the three datasets for Tokyo Metro and Toei, keyed endpoint first when a key is set,
 * then the keyless public centre. Cached; concurrent callers share one load; never throws.
 */
export class OdptSeatSource {
  private data: { lines: Map<LineId, LineSeatData>; aliases: Map<LineId, Record<string, string>> } | null = null;
  private loadedAt = -Infinity;
  private failedAt = -Infinity;
  private inflight: Promise<void> | null = null;
  private readonly fetchImpl: FetchLike;
  private readonly now: () => number;

  constructor(private readonly opts: OdptSeatSourceOptions) {
    this.fetchImpl = opts.fetchImpl ?? fetch;
    this.now = opts.now ?? Date.now;
  }

  /** Per-line data, or null when the line has none (yet). */
  async line(line: LineId): Promise<{ data: LineSeatData; aliases: Record<string, string> } | null> {
    await this.ensure();
    const data = this.data?.lines.get(line);
    return data ? { data, aliases: this.data?.aliases.get(line) ?? {} } : null;
  }

  private async ensure(): Promise<void> {
    const t = this.now();
    // Fresh data, or backing off after a failure (stale data keeps serving meanwhile).
    if (t - this.loadedAt < (this.opts.ttlMs ?? 24 * 3_600_000)) return;
    if (t - this.failedAt < (this.opts.retryMs ?? 30 * 60_000)) return;
    this.inflight ??= this.load().finally(() => {
      this.inflight = null;
    });
    await this.inflight;
  }

  private async load(): Promise<void> {
    const results: Record<SeatDataType, unknown[]> = { Railway: [], PassengerSurvey: [], StationFacility: [] };
    const jobs = SEAT_DATA_TYPES.flatMap((type) => SEAT_OPERATORS.map((op) => ({ type, op })));
    const answers = await Promise.all(jobs.map(({ type, op }) => this.fetchFirst(type, op)));
    let ok = 0;
    answers.forEach((items, i) => {
      if (!items) return;
      results[jobs[i]!.type].push(...items);
      ok++;
    });
    const built = buildLineSeatData(results.Railway, results.PassengerSurvey, results.StationFacility);
    if (built.lines.size === 0) {
      this.failedAt = this.now();
      this.opts.logger?.warn(`[seats] no ODPT seat data (${ok} of ${SEAT_DATA_TYPES.length * SEAT_OPERATORS.length} requests answered)`);
      return;
    }
    this.data = built;
    this.loadedAt = this.now();
  }

  private async fetchFirst(type: SeatDataType, operator: string): Promise<unknown[] | null> {
    const bases: Array<{ base: string; key: string | null }> = [];
    if (this.opts.consumerKey) bases.push({ base: ODPT_API, key: this.opts.consumerKey });
    bases.push({ base: ODPT_PUBLIC_API, key: null });
    for (const { base, key } of bases) {
      const u = new URL(`${base}/odpt:${type}`);
      u.searchParams.set("odpt:operator", `odpt.Operator:${operator}`);
      if (key) u.searchParams.set("acl:consumerKey", key);
      try {
        const res = await this.fetchImpl(u.toString(), {
          headers: { "User-Agent": USER_AGENT, Accept: "application/json" },
          signal: AbortSignal.timeout(this.opts.timeoutMs ?? 20_000),
        });
        if (!res.ok) continue;
        const body = (await res.json()) as unknown;
        if (Array.isArray(body) && body.length > 0) return body;
      } catch {
        // try the next base
      }
    }
    return null;
  }
}
