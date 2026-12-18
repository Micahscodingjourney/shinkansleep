/**
 * Wave 3 (report, docs/WAVE3.md §6): GET /v1/fares behind a small cache.
 *
 * For a pair of catalog stations, one option per operator that serves both: JR East from the km graph and
 * fare-band table (`jr.ts`), Tokyo Metro / Toei / private lines from ODPT `odpt:RailwayFare` (`odpt.ts`).
 * No through fares between operators (a Metro + JR trip is two passes; the app compares per operator).
 * Fails soft: an operator that errors is left out; no option at all → `no_fare`.
 */
import { withTimeout } from "../http/auth.js";
import { POSITION_STATIONS } from "../positions/stations.js";
import type { FetchLike } from "../providers/types.js";
import { JR_STATIONS, JR_TABLE_VERSION, jrFare } from "./jr.js";
import { fetchRailwayFares, ODPT_FARE_OPERATORS, type OdptFareOperator, odptNameCandidates, odptPass, pickFare, railwaysAt, stationsOf } from "./odpt.js";
import type { FareOptionJson, FaresJson, FaresResult } from "./types.js";

export interface FaresDeps {
  fetchImpl?: FetchLike;
  consumerKey: string | null;
  now?: () => Date;
  operators?: readonly OdptFareOperator[];
  logger?: Pick<Console, "warn">;
}

const ODPT_TTL_MS = 24 * 3_600_000;
const FAILURE_TTL_MS = 10 * 60_000;
const RESULT_TTL_MS = 6 * 3_600_000;
/** At most this many ODPT requests for one operator and one answer. */
const MAX_TRIES_PER_OPERATOR = 4;
const FETCH_TIMEOUT_MS = 8_000;
const CACHE_MAX = 2_000;

/** JR East lines (app ids) with a position station list, i.e. every JR commuter line we know stations for. */
const JR_LINES = Object.keys(POSITION_STATIONS).filter((l) => !l.startsWith("metro") && !l.startsWith("toei"));

function linesServing(lines: readonly string[], from: string, to: string): string[] {
  const both = lines.filter((l) => stationsOf(l).includes(from) && stationsOf(l).includes(to));
  if (both.length > 0) return both;
  return lines.filter((l) => stationsOf(l).includes(from) || stationsOf(l).includes(to));
}

/** True when the slug is a station we can price on any operator. */
export function isFareStation(slug: string): boolean {
  if (JR_STATIONS.has(slug)) return true;
  return ODPT_FARE_OPERATORS.some((op) => railwaysAt(op, slug).length > 0);
}

export class FaresService {
  private readonly fetchImpl: FetchLike;
  private readonly consumerKey: string | null;
  private readonly now: () => Date;
  private readonly operators: readonly OdptFareOperator[];
  private readonly logger: Pick<Console, "warn">;
  private readonly odptCache = new Map<string, { at: number; ttl: number; items: unknown }>();
  private readonly results = new Map<string, { at: number; result: FaresResult }>();

  constructor(deps: FaresDeps) {
    this.fetchImpl = deps.fetchImpl ?? ((input, init) => fetch(input, init));
    this.consumerKey = deps.consumerKey;
    this.now = deps.now ?? (() => new Date());
    this.operators = deps.operators ?? ODPT_FARE_OPERATORS;
    this.logger = deps.logger ?? console;
  }

  async fares(from: string, to: string): Promise<FaresResult> {
    if (!isFareStation(from) || !isFareStation(to)) return { ok: false, error: "unknown_station" };
    const key = `${from}|${to}`;
    const nowMs = this.now().getTime();
    const cached = this.results.get(key);
    if (cached && nowMs - cached.at < RESULT_TTL_MS) return cached.result;

    const options: FareOptionJson[] = [];
    const notes: string[] = [];
    const jr = jrFare(from, to);
    if (jr) {
      options.push({
        id: "jr-east",
        operator: "JR-East",
        lines: linesServing(JR_LINES, from, to),
        ticketFare: jr.ticketFare,
        icFare: jr.icFare,
        commuterPass: jr.commuterPass,
        distanceKm: jr.km,
        source: "table",
        estimate: true,
        tableVersion: JR_TABLE_VERSION,
      });
      notes.push("JR East fares are estimates from a fare-band table on the shortest route.");
    }
    const odpt = await Promise.all(this.operators.map((op) => this.odptOption(op, from, to).catch(() => null)));
    for (const o of odpt) if (o) options.push(o);
    if (options.some((o) => o.source === "odpt" && o.commuterPass)) notes.push("Subway commuter-pass prices are estimates from fare-band tables.");
    options.sort((a, b) => a.icFare - b.icFare || a.id.localeCompare(b.id));

    const result: FaresResult =
      options.length === 0 ? { ok: false, error: "no_fare" } : { ok: true, body: { from, to, options, notes, generatedAt: this.now().toISOString() } satisfies FaresJson };
    // A miss caused by ODPT being down should not stick for hours.
    const anyOperatorPossible = this.operators.some((op) => railwaysAt(op, from).length > 0 && railwaysAt(op, to).length > 0);
    if (result.ok || !anyOperatorPossible) {
      if (this.results.size >= CACHE_MAX) this.results.clear();
      this.results.set(key, { at: nowMs, result });
    }
    return result;
  }

  private async odptOption(op: OdptFareOperator, from: string, to: string): Promise<FareOptionJson | null> {
    const atFrom = railwaysAt(op, from);
    const atTo = railwaysAt(op, to);
    if (atFrom.length === 0 || atTo.length === 0) return null;
    if (op.keyed && !this.consumerKey) return null;
    // Ask from the origin first, then from the destination (fares are symmetric).
    const attempts: Array<{ id: string; target: string }> = [];
    for (const [stations, target] of [
      [atFrom.map((r) => ({ ...r, station: from })), to],
      [atTo.map((r) => ({ ...r, station: to })), from],
    ] as const) {
      for (const r of stations) for (const name of odptNameCandidates(r.station)) attempts.push({ id: `odpt.Station:${op.operator}.${r.railway}.${name}`, target });
    }
    let tries = 0;
    for (const a of attempts) {
      if (tries >= MAX_TRIES_PER_OPERATOR) break;
      const items = await this.railwayFares(op, a.id, () => tries++);
      const fare = pickFare(items, a.target);
      if (!fare) continue;
      const pass = odptPass(op, fare.ticketFare);
      return {
        id: op.id,
        operator: op.operator,
        lines: linesServing(Object.values(op.railways), from, to),
        ticketFare: fare.ticketFare,
        icFare: fare.icFare,
        commuterPass: pass,
        distanceKm: null,
        source: "odpt",
        estimate: pass !== null,
        tableVersion: pass ? op.passTableVersion : null,
      };
    }
    return null;
  }

  /** Cached ODPT answer for one from-station (failures cached briefly as an empty list). */
  private async railwayFares(op: OdptFareOperator, stationId: string, onFetch: () => void): Promise<unknown> {
    const nowMs = this.now().getTime();
    const hit = this.odptCache.get(stationId);
    if (hit && nowMs - hit.at < hit.ttl) return hit.items;
    onFetch();
    let items: unknown = [];
    let ttl = ODPT_TTL_MS;
    try {
      items = await withTimeout(fetchRailwayFares(this.fetchImpl, op, stationId, this.consumerKey), FETCH_TIMEOUT_MS);
      if (!Array.isArray(items)) items = [];
    } catch (err) {
      ttl = FAILURE_TTL_MS;
      this.logger.warn(`[fares] ${stationId}: ${err instanceof Error ? err.message : String(err)}`);
    }
    if (this.odptCache.size >= CACHE_MAX) this.odptCache.clear();
    this.odptCache.set(stationId, { at: nowMs, ttl, items });
    return items;
  }
}
