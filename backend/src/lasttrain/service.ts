/**
 * Wave 2 (evening, docs/WAVE2.md §7): GET /v1/last-train behind a small cache.
 *
 * Loads the evening trains of every railway in `LAST_TRAIN_RAILWAYS` from ODPT (12 h cache per
 * railway, loads de-duplicated, failures cached briefly and skipped), plans the scheduled and the
 * live (delay-adjusted) last connection, and answers with the live one. Fails soft: no data → null.
 */
import { withTimeout } from "../http/auth.js";
import { isHolidayDate } from "../ml/calendar.js";
import type { FetchLike } from "../providers/types.js";
import type { LineStatus } from "../types.js";
import { calendarMatches, type DayType, fetchRailwayTrains, LAST_TRAIN_RAILWAYS, type RailwaySource, SERVICE_DAY_START_MIN, type TimetableTrain } from "./odpt.js";
import { DEFAULT_TRANSFER_MIN, planLastConnection, type PlanLeg, stationsIn } from "./planner.js";

/** Minutes from the station entrance to the first platform; `leaveBy` = first departure − this. */
export const GATE_TO_PLATFORM_MIN = 3;
/** Live delays are applied to trains leaving within this many minutes of now (they rarely last all night). */
export const LIVE_HORIZON_MIN = 120;
/** Statuses older than this are ignored (docs/ARCHITECTURE.md fail-safe rule). */
export const STATUS_MAX_AGE_MS = 10 * 60_000;

export interface LastTrainLegJson {
  line: string;
  from: string;
  to: string;
  departs: string;
  arrives: string;
  trainNumber: string | null;
  delayMin: number;
}

export interface LastTrainJson {
  from: string;
  to: string;
  serviceDate: string;
  legs: LastTrainLegJson[];
  leaveBy: string;
  source: "odpt";
  live: {
    delayed: boolean;
    /** The delays cost the scheduled last connection: these legs leave earlier than the timetable's. */
    lostConnection: boolean;
    /** The timetable's leaveBy, when the live one is earlier. */
    scheduledLeaveBy: string | null;
    note: string | null;
  };
  generatedAt: string;
}

export type LastTrainResult = { ok: true; body: LastTrainJson } | { ok: false; error: "no_timetable" | "no_connection" };

export interface LastTrainDeps {
  fetchImpl?: FetchLike;
  consumerKey: string | null;
  /** Current line statuses (the aggregator). Errors or a slow answer mean "no live data". */
  statuses?: () => Promise<LineStatus[]>;
  now?: () => Date;
  railways?: readonly RailwaySource[];
  logger?: Pick<Console, "warn">;
}

const TIMETABLE_TTL_MS = 12 * 3_600_000;
const FAILURE_TTL_MS = 10 * 60_000;
const RESULT_TTL_MS = 60_000;

/** The service day of `at`: the Japan date of (at − 3 h). Its 00:00 JST in UTC ms. */
export function serviceDay(at: Date): { date: string; startMs: number; dayType: DayType } {
  const jst = new Date(at.getTime() + 9 * 3_600_000 - SERVICE_DAY_START_MIN * 60_000);
  const date = jst.toISOString().slice(0, 10);
  const startMs = Date.UTC(jst.getUTCFullYear(), jst.getUTCMonth(), jst.getUTCDate()) - 9 * 3_600_000;
  const weekday = jst.getUTCDay();
  const dayType: DayType = weekday === 0 || isHolidayDate(date) ? "holiday" : weekday === 6 ? "saturday" : "weekday";
  return { date, startMs, dayType };
}

/** Human note on the live situation (English; the app shows it as is). */
function liveNote(delayedLines: Map<string, number>, suspended: string[], lost: boolean, scheduled: PlanLeg[] | null, live: PlanLeg[], clock: (m: number) => string): string | null {
  const parts: string[] = [];
  if (lost && scheduled) {
    parts.push(`With current delays the ${clock(scheduled[0]!.departs)} may miss its connection: take the ${clock(live[0]!.departs)} instead.`);
  }
  const used = new Set(live.map((l) => l.line));
  for (const [line, min] of delayedLines) if (used.has(line)) parts.push(`${line} about ${min} min late; connections planned with the delay.`);
  for (const line of suspended) parts.push(`${line} suspended; routes avoid it.`);
  return parts.length > 0 ? parts.join(" ") : null;
}

export class LastTrainService {
  private readonly fetchImpl: FetchLike;
  private readonly now: () => Date;
  private readonly railways: readonly RailwaySource[];
  private readonly logger: Pick<Console, "warn">;
  private readonly timetables = new Map<string, { at: number; trains: TimetableTrain[]; failed: boolean }>();
  private readonly loading = new Map<string, Promise<TimetableTrain[]>>();
  private readonly results = new Map<string, { at: number; result: LastTrainResult }>();

  constructor(private readonly deps: LastTrainDeps) {
    this.fetchImpl = deps.fetchImpl ?? fetch;
    this.now = deps.now ?? (() => new Date());
    this.railways = deps.railways ?? LAST_TRAIN_RAILWAYS;
    this.logger = deps.logger ?? console;
  }

  private async railwayTrains(source: RailwaySource): Promise<TimetableTrain[]> {
    const nowMs = this.now().getTime();
    const cached = this.timetables.get(source.railway);
    if (cached && nowMs - cached.at < (cached.failed ? FAILURE_TTL_MS : TIMETABLE_TTL_MS)) return cached.trains;
    let p = this.loading.get(source.railway);
    if (!p) {
      p = fetchRailwayTrains(this.fetchImpl, source, this.deps.consumerKey)
        .then((trains) => {
          this.timetables.set(source.railway, { at: this.now().getTime(), trains, failed: trains.length === 0 });
          return trains;
        })
        .catch((err: unknown) => {
          this.logger.warn(`[lasttrain] ${source.railway}: ${err instanceof Error ? err.message : String(err)}`);
          this.timetables.set(source.railway, { at: this.now().getTime(), trains: [], failed: true });
          return [] as TimetableTrain[];
        })
        .finally(() => this.loading.delete(source.railway));
      this.loading.set(source.railway, p);
    }
    return p;
  }

  private async liveStatuses(): Promise<LineStatus[] | null> {
    if (!this.deps.statuses) return null;
    try {
      return await withTimeout(this.deps.statuses(), 3_000);
    } catch {
      return null;
    }
  }

  async lastTrain(from: string, to: string, at: Date): Promise<LastTrainResult> {
    const day = serviceDay(at);
    const notBefore = Math.floor((at.getTime() - day.startMs) / 60_000);
    const key = `${from}|${to}|${day.date}|${notBefore}`;
    const nowMs = this.now().getTime();
    const hit = this.results.get(key);
    if (hit && nowMs - hit.at < RESULT_TTL_MS) return hit.result;

    const loaded = (await Promise.all(this.railways.map((r) => this.railwayTrains(r)))).flat();
    const trains = loaded.filter((t) => calendarMatches(t.calendar, day.dayType));
    const result = await this.plan(trains, from, to, notBefore, day);
    if (this.results.size > 2_000) this.results.clear();
    this.results.set(key, { at: nowMs, result });
    return result;
  }

  private async plan(trains: TimetableTrain[], from: string, to: string, notBefore: number, day: { date: string; startMs: number }): Promise<LastTrainResult> {
    const known = stationsIn(trains);
    if (!known.has(from) || !known.has(to)) return { ok: false, error: "no_timetable" };

    const scheduled = planLastConnection({ trains, from, to, notBefore, transferMin: DEFAULT_TRANSFER_MIN });
    if (!scheduled) return { ok: false, error: "no_connection" };

    // Live: fresh statuses only. Delayed → later arrivals; suspended → left out.
    const nowMs = this.now().getTime();
    const delays = new Map<string, number>();
    const suspended: string[] = [];
    for (const s of (await this.liveStatuses()) ?? []) {
      if (nowMs - Date.parse(s.fetchedAt) > STATUS_MAX_AGE_MS) continue;
      if (s.kind === "suspended") suspended.push(s.line);
      else if ((s.kind === "delayed" || s.kind === "notice") && s.delayMinutes && s.delayMinutes > 0) delays.set(s.line, s.delayMinutes);
    }
    const nowMin = Math.floor((nowMs - day.startMs) / 60_000);
    const live =
      delays.size > 0 || suspended.length > 0
        ? planLastConnection({
            trains,
            from,
            to,
            notBefore,
            transferMin: DEFAULT_TRANSFER_MIN,
            delays,
            liveFrom: nowMin - 30,
            liveUntil: nowMin + LIVE_HORIZON_MIN,
            excluded: new Set(suspended),
          })
        : scheduled;
    // Fail safe: if the live plan finds nothing (e.g. the only line is suspended), report that, never the timetable.
    if (!live) return { ok: false, error: "no_connection" };

    const iso = (m: number) => new Date(day.startMs + m * 60_000).toISOString();
    const clock = (m: number) => `${String(Math.floor(m / 60) % 24).padStart(2, "0")}:${String(m % 60).padStart(2, "0")}`;
    const leaveByMin = (legs: PlanLeg[]) => legs[0]!.departs - GATE_TO_PLATFORM_MIN;
    // Never later than the timetable: delays can only move leaveBy earlier.
    const liveLeave = Math.min(leaveByMin(live), leaveByMin(scheduled));
    const lost = live[0]!.departs < scheduled[0]!.departs;
    const usedDelays = new Map([...delays].filter(([line]) => live.some((l) => l.line === line && l.delayMin > 0)));
    return {
      ok: true,
      body: {
        from,
        to,
        serviceDate: day.date,
        legs: live.map((l) => ({
          line: l.line,
          from: l.from,
          to: l.to,
          departs: iso(l.departs),
          arrives: iso(l.arrives),
          trainNumber: l.trainNumber,
          delayMin: l.delayMin,
        })),
        leaveBy: iso(liveLeave),
        source: "odpt",
        live: {
          delayed: lost || live.some((l) => l.delayMin > 0),
          lostConnection: lost,
          scheduledLeaveBy: lost ? iso(leaveByMin(scheduled)) : null,
          note: liveNote(usedDelays, suspended.filter((l) => scheduled.some((s) => s.line === l)), lost, scheduled, live, clock),
        },
        generatedAt: this.now().toISOString(),
      },
    };
  }
}
