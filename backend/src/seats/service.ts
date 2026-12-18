/**
 * Sleep-seat planner service (docs/WAVE2.md §6): `GET /v1/seats` answers and the "seat" /
 * "standing" rider reports that update the model. Informational only: nothing here touches alarms.
 */
import { randomUUID } from "node:crypto";
import { z } from "zod";
import { isHoliday } from "../ml/calendar.js";
import { jst } from "../ml/time.js";
import { TokenBucketLimiter } from "../reports/rateLimit.js";
import { hashDeviceId } from "../reports/service.js";
import { LINES, type LineId, SUBWAY_LINES } from "../types.js";
import { posterior } from "./model.js";
import { type OdptSeatSource, stationKey } from "./odpt.js";
import { subwayPrior } from "./prior.js";
import { SHINKANSEN_STATIONS, shinkansenPrior } from "./shinkansen.js";
import { type CellDirection, SeatStats } from "./stats.js";
import type { DayType, LineSeatData, SeatCar, SeatsResponse } from "./types.js";

export const SEAT_MODEL_VERSION = "seats-bb-v1";
/** Report kinds handled here (POST /v1/reports with kind "seat" | "standing"). */
export const SEAT_REPORT_KINDS = ["seat", "standing"] as const;
export type SeatReportKind = (typeof SEAT_REPORT_KINDS)[number];
export const isSeatReportKind = (v: unknown): v is SeatReportKind => typeof v === "string" && (SEAT_REPORT_KINDS as readonly string[]).includes(v);

/** One seat report per device and line per 30 min. */
export const SEAT_DUPLICATE_WINDOW_MS = 30 * 60_000;
/** A ride time older than this (or in the future) is replaced by the time received. */
const MAX_RIDE_AGE_MS = 12 * 3_600_000;

export const seatReportSchema = z.object({
  line: z.enum(LINES),
  kind: z.enum(SEAT_REPORT_KINDS),
  /** Boarding station. */
  station: z.string().trim().min(1).max(60),
  /** Destination (gives the direction). */
  to: z.string().trim().min(1).max(60).optional(),
  car: z.number().int().min(1).max(20).optional(),
  /** When the ride started (ISO-8601); defaults to when the report arrives. */
  at: z.iso.datetime({ offset: true }).optional(),
  deviceId: z.uuid(),
});
export type SeatReportInput = z.infer<typeof seatReportSchema>;

export const seatQuerySchema = z.object({
  line: z.enum(LINES),
  from: z.string().trim().min(1).max(60),
  to: z.string().trim().min(1).max(60),
  at: z.iso.datetime({ offset: true }).optional(),
});
export type SeatQueryInput = z.infer<typeof seatQuerySchema>;

export type SeatsResult =
  | { ok: true; body: SeatsResponse }
  | { ok: false; status: 404; error: "unsupported_line" | "unknown_station" | "no_seat_data" }
  | { ok: false; status: 400; error: "same_station" };

export type SeatReportResult =
  | { ok: true; report: { id: string; receivedAt: string; line: LineId; kind: SeatReportKind; station: string } }
  | { ok: false; error: "rate_limited" | "duplicate"; retryAfterSec: number };

export interface SeatServiceOptions {
  source: Pick<OdptSeatSource, "line"> | null;
  stats: SeatStats;
  now?: () => Date;
  deviceLimiter?: TokenBucketLimiter;
  ipLimiter?: TokenBucketLimiter;
}

export function dayType(at: Date): DayType {
  const { weekday } = jst(at);
  return weekday === 0 || weekday === 6 || isHoliday(at) ? "holiday" : "weekday";
}

const round2 = (x: number) => Math.round(x * 100) / 100;
const pct = (p: number) => Math.round(p * 100);

interface Resolved {
  kind: "subway" | "shinkansen";
  fromIndex: number;
  toIndex: number;
  fromKey: string;
  toKey: string;
  fromName: string;
  toName: string;
  data: LineSeatData | null;
}

export class SeatService {
  private readonly now: () => Date;
  private readonly deviceLimiter: TokenBucketLimiter;
  private readonly ipLimiter: TokenBucketLimiter;
  private readonly lastReport = new Map<string, number>();

  constructor(private readonly opts: SeatServiceOptions) {
    this.now = opts.now ?? (() => new Date());
    const clock = () => this.now().getTime();
    this.deviceLimiter = opts.deviceLimiter ?? new TokenBucketLimiter(4, 1 / 600, clock);
    this.ipLimiter = opts.ipLimiter ?? new TokenBucketLimiter(30, 1 / 20, clock);
  }

  static supports(line: LineId): boolean {
    return SHINKANSEN_STATIONS[line] !== undefined || (SUBWAY_LINES as readonly string[]).includes(line);
  }

  /** Station names/ids → line positions. null station index = unknown on this line. */
  private async resolve(line: LineId, from: string, to: string | undefined): Promise<Resolved | "unsupported_line" | "no_seat_data" | "unknown_station"> {
    const shinkansen = SHINKANSEN_STATIONS[line];
    if (shinkansen) {
      const keys = shinkansen.map(stationKey);
      const fi = keys.indexOf(stationKey(from));
      const ti = to === undefined ? -1 : keys.indexOf(stationKey(to));
      if (fi < 0 || (to !== undefined && ti < 0)) return "unknown_station";
      const name = (i: number) => shinkansen[i]!.split("-").map((w) => w[0]!.toUpperCase() + w.slice(1)).join("-");
      return { kind: "shinkansen", fromIndex: fi, toIndex: ti, fromKey: keys[fi]!, toKey: ti >= 0 ? keys[ti]! : "", fromName: name(fi), toName: ti >= 0 ? name(ti) : "", data: null };
    }
    if (!(SUBWAY_LINES as readonly string[]).includes(line)) return "unsupported_line";
    const got = await this.opts.source?.line(line).catch(() => null);
    if (!got) return "no_seat_data";
    const lookup = (name: string) => {
      const k = stationKey(name);
      const key = got.aliases[k] ?? got.aliases[name.trim()] ?? k;
      return got.data.stations.findIndex((s) => s.key === key);
    };
    const fi = lookup(from);
    const ti = to === undefined ? -1 : lookup(to);
    if (fi < 0 || (to !== undefined && ti < 0)) return "unknown_station";
    const st = got.data.stations;
    return { kind: "subway", fromIndex: fi, toIndex: ti, fromKey: st[fi]!.key, toKey: ti >= 0 ? st[ti]!.key : "", fromName: st[fi]!.name, toName: ti >= 0 ? st[ti]!.name : "", data: got.data };
  }

  async seats(q: SeatQueryInput): Promise<SeatsResult> {
    const now = this.now();
    const at = q.at ? new Date(q.at) : now;
    if (!SeatService.supports(q.line)) return { ok: false, status: 404, error: "unsupported_line" };
    const r = await this.resolve(q.line, q.from, q.to);
    if (typeof r === "string") return { ok: false, status: 404, error: r };
    if (r.fromIndex === r.toIndex) return { ok: false, status: 400, error: "same_station" };
    const dir = r.toIndex > r.fromIndex ? "asc" : "desc";
    const { hour } = jst(at);
    const day = dayType(at);

    let priors: Array<{ car: number; mu: number; crowding?: number }>;
    let shinkansenInfo: ReturnType<typeof shinkansenPrior> = null;
    if (r.kind === "shinkansen") {
      shinkansenInfo = shinkansenPrior({ line: q.line, fromIndex: r.fromIndex, toIndex: r.toIndex, at, day });
      if (!shinkansenInfo) return { ok: false, status: 404, error: "unsupported_line" };
      priors = shinkansenInfo.cars;
    } else {
      priors = subwayPrior({ data: r.data!, fromIndex: r.fromIndex, toIndex: r.toIndex, hour, day });
    }

    const counts = await this.opts.stats.collect({ line: q.line, dir, station: r.fromKey, hour, day }, now, new Set(priors.map((p) => p.car)));
    const post = posterior(priors, counts.cars, counts.unassigned);

    // Destination platform: where each car stops relative to exits and transfers.
    const exitsByCar = new Map<number, string[]>();
    const transfersByCar = new Map<number, string[]>();
    if (r.data) {
      const odptDir = dir === "asc" ? r.data.ascending : r.data.descending;
      const atDest = r.data.spots.filter((s) => s.station === r.toKey);
      const matching = atDest.filter((s) => odptDir === null || s.direction === null || s.direction === odptDir);
      for (const s of matching.length > 0 ? matching : atDest) {
        if (s.exits.length) exitsByCar.set(s.car, [...new Set([...(exitsByCar.get(s.car) ?? []), ...s.exits])]);
        if (s.transfers.length) transfersByCar.set(s.car, [...new Set([...(transfersByCar.get(s.car) ?? []), ...s.transfers])]);
      }
    }
    let exitCar: SeatsResponse["exitCar"] = null;
    for (const [car, exits] of [...exitsByCar].sort((a, b) => b[1].length - a[1].length || a[0] - b[0])) {
      exitCar = { car, exitName: exits[0]! };
      break;
    }

    const carCount = priors.length;
    const cars: SeatCar[] = post.map((p, i) => {
      const prior = priors[i]!;
      const exits = exitsByCar.get(p.car);
      const transfers = transfersByCar.get(p.car);
      let note: string | null = null;
      if (shinkansenInfo) {
        note = shinkansenInfo.allReservedNozomi
          ? "Non-reserved on Hikari and Kodama only: Nozomi is all-reserved this season"
          : p.car === 1 && shinkansenInfo.origin
            ? "Non-reserved, far end of the platform: shortest queue"
            : "Non-reserved";
      } else if (transfers?.length) note = `Change for ${transfers[0]} at ${r.toName}`;
      else if (exits?.length) note = `By the ${exits[0]} exit at ${r.toName}`;
      else if (p.n >= 1) note = `${Math.round(p.n)} rider report${Math.round(p.n) === 1 ? "" : "s"} near this time`;
      else if ((prior.crowding ?? 1) >= 1.2) note = "Busy stairs nearby: more people board here";
      else if ((prior.crowding ?? 1) <= 0.85) note = "Fewer people board here";
      else if (carCount > 2 && (p.car === 1 || p.car === carCount)) note = "End car";
      return { car: p.car, pSeat: round2(p.pSeat), nearExit: (exits?.length ?? 0) > 0, note };
    });

    const bestIdx = cars.reduce((bi, c, i) => {
      const b = cars[bi]!;
      if (c.pSeat > b.pSeat) return i;
      if (c.pSeat === b.pSeat && c.nearExit && !b.nearExit) return i;
      return bi;
    }, 0);
    const best = cars[bestIdx]!;
    const bestPost = post[bestIdx]!;
    const bestPrior = priors[bestIdx]!;
    let reason: string;
    if (bestPost.n >= 1) reason = `Riders often find seats in car ${best.car} around this time.`;
    else if (shinkansenInfo?.origin) reason = `The train starts here: queue at the car ${best.car} marker for the best odds.`;
    else if ((bestPrior.crowding ?? 1) <= 0.9) reason = `Away from the busiest stairs, so fewer people squeeze into car ${best.car}.`;
    else reason = `Best seat odds of the ${carCount} cars.`;

    const crowd = counts.effective >= 1;
    return {
      ok: true,
      body: {
        line: q.line,
        from: r.fromKey,
        to: r.toKey,
        at: at.toISOString(),
        cars,
        best: { car: best.car, pSeat: best.pSeat, reason },
        exitCar,
        source: `${r.kind === "subway" ? "odpt" : "prior"}${crowd ? "+crowd" : ""}`,
        reports: Math.round(counts.effective * 10) / 10,
        modelVersion: SEAT_MODEL_VERSION,
        generatedAt: now.toISOString(),
      },
    };
  }

  /** A "got a seat" / "standing" report after the ride. Rate limited and deduplicated per device. */
  async report(input: SeatReportInput, clientIp: string): Promise<SeatReportResult> {
    const now = this.now();
    const deviceHash = hashDeviceId(input.deviceId);
    const wait = Math.max(this.ipLimiter.check(`ip:${clientIp}`), this.deviceLimiter.check(`dev:${deviceHash}`));
    if (wait > 0) return { ok: false, error: "rate_limited", retryAfterSec: wait };
    const dupKey = `${deviceHash}|${input.line}`;
    const last = this.lastReport.get(dupKey);
    if (last !== undefined && now.getTime() - last < SEAT_DUPLICATE_WINDOW_MS) {
      return { ok: false, error: "duplicate", retryAfterSec: Math.max(1, Math.ceil((last + SEAT_DUPLICATE_WINDOW_MS - now.getTime()) / 1000)) };
    }
    this.ipLimiter.take(`ip:${clientIp}`);
    this.deviceLimiter.take(`dev:${deviceHash}`);
    this.lastReport.delete(dupKey);
    this.lastReport.set(dupKey, now.getTime());
    while (this.lastReport.size > 50_000) this.lastReport.delete(this.lastReport.keys().next().value!);

    const rideAt = input.at ? new Date(input.at) : now;
    const age = now.getTime() - rideAt.getTime();
    const at = age >= -5 * 60_000 && age <= MAX_RIDE_AGE_MS ? rideAt : now;

    // Resolve the line position when we can; otherwise keep the report at line level.
    const r = SeatService.supports(input.line) ? await this.resolve(input.line, input.station, input.to).catch(() => null) : null;
    let station = stationKey(input.station);
    let dir: CellDirection = "?";
    let car = 0;
    if (r && typeof r !== "string") {
      station = r.fromKey;
      if (r.toIndex >= 0 && r.toIndex !== r.fromIndex) dir = r.toIndex > r.fromIndex ? "asc" : "desc";
      const maxCar = r.kind === "shinkansen" ? 3 : (r.data?.cars ?? 0);
      if (input.car !== undefined && input.car <= maxCar) car = input.car;
    }
    await this.opts.stats.add({ line: input.line, dir, station, car, hour: jst(at).hour, day: dayType(at) }, input.kind === "seat", at);
    return { ok: true, report: { id: randomUUID(), receivedAt: now.toISOString(), line: input.line, kind: input.kind, station: input.station } };
  }
}
