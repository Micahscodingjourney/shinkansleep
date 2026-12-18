/**
 * Shinkansen non-reserved (自由席) seat prior (docs/WAVE2.md §6). Only the non-reserved cars count:
 * cars 1-3 on the Tōkaidō/San'yō Nozomi and Hikari (and Kodama, which has more), cars 1-3 on the
 * Kyūshū Mizuho/Sakura. Hayabusa, Komachi and friends are all-reserved, so other lines are not served.
 *
 * Prior mean by time of day and day type, lowered in peak travel seasons (New Year, Golden Week,
 * Obon: JR Central runs the Nozomi all-reserved then, so only Hikari/Kodama keep non-reserved
 * cars), raised at the starting station (you can queue at the car's platform marker) and lowered
 * at busy intermediate stops. Car 1 is at the far end of the platform at Tokyo/Shin-Ōsaka/Hakata
 * (fewer people walk that far).
 */
import { isHolidayEve, isPeakTravel } from "../ml/calendar.js";
import { jst } from "../ml/time.js";
import type { LineId } from "../types.js";
import type { DayType } from "./types.js";

/** Station order (the app's `StationCatalog` ids) for the lines with non-reserved cars. */
export const SHINKANSEN_STATIONS: Partial<Record<LineId, readonly string[]>> = {
  tokaido: ["tokyo", "shinagawa", "shin-yokohama", "odawara", "atami", "mishima", "shin-fuji", "shizuoka", "kakegawa", "hamamatsu", "toyohashi", "mikawa-anjo", "nagoya", "gifu-hashima", "maibara", "kyoto", "shin-osaka"],
  sanyo: ["shin-osaka", "shin-kobe", "nishi-akashi", "himeji", "aioi", "okayama", "shin-kurashiki", "fukuyama", "shin-onomichi", "mihara", "higashi-hiroshima", "hiroshima", "shin-iwakuni", "tokuyama", "shin-yamaguchi", "asa", "shin-shimonoseki", "kokura", "hakata"],
  kyushu: ["hakata", "shin-tosu", "kurume", "chikugo-funagoya", "shin-omuta", "shin-tamana", "kumamoto", "shin-yatsushiro", "shin-minamata", "izumi", "sendai-kagoshima", "kagoshima-chuo"],
};

/** Non-reserved cars served per line. */
export const NON_RESERVED_CARS: Partial<Record<LineId, readonly number[]>> = { tokaido: [1, 2, 3], sanyo: [1, 2, 3], kyushu: [1, 2, 3] };

/** Lines whose fast service (Nozomi) goes all-reserved in peak seasons. */
const ALL_RESERVED_IN_PEAK: ReadonlySet<LineId> = new Set<LineId>(["tokaido", "sanyo"]);

/** Big intermediate stops where many people queue for the same cars. */
const BUSY_INTERMEDIATE = new Set(["shinagawa", "shin-yokohama", "nagoya", "kyoto", "shin-kobe", "okayama", "hiroshima", "kokura", "kumamoto"]);

/** Base P(seat in a non-reserved car) by JST hour on a working day. */
const WEEKDAY_BASE = [0.6, 0.6, 0.6, 0.6, 0.6, 0.6, 0.75, 0.5, 0.45, 0.55, 0.7, 0.7, 0.68, 0.7, 0.7, 0.65, 0.55, 0.45, 0.45, 0.5, 0.6, 0.65, 0.7, 0.7];
/** Weekends and holidays: busy late morning out, afternoon back. */
const HOLIDAY_BASE = [0.6, 0.6, 0.6, 0.6, 0.6, 0.6, 0.7, 0.6, 0.5, 0.45, 0.45, 0.5, 0.55, 0.55, 0.5, 0.45, 0.4, 0.4, 0.45, 0.5, 0.6, 0.65, 0.7, 0.7];

const CAR_FACTOR: Record<number, number> = { 1: 1.06, 2: 1, 3: 0.94 };

export interface ShinkansenPriorInput {
  line: LineId;
  fromIndex: number;
  toIndex: number;
  at: Date;
  day: DayType;
}

export interface ShinkansenPrior {
  cars: Array<{ car: number; mu: number }>;
  peakSeason: boolean;
  allReservedNozomi: boolean;
  origin: boolean;
}

const clamp = (x: number, lo: number, hi: number) => Math.min(hi, Math.max(lo, x));

export function shinkansenPrior({ line, fromIndex, toIndex, at, day }: ShinkansenPriorInput): ShinkansenPrior | null {
  const stations = SHINKANSEN_STATIONS[line];
  const cars = NON_RESERVED_CARS[line];
  if (!stations || !cars) return null;
  const { hour } = jst(at);
  let base = (day === "weekday" ? WEEKDAY_BASE : HOLIDAY_BASE)[hour] ?? 0.6;
  // Friday (or a holiday eve) evening and Sunday afternoon: weekend travel.
  if (isHolidayEve(at) && hour >= 15) base *= 0.8;
  if (jst(at).weekday === 0 && hour >= 13 && hour <= 20) base *= 0.85;
  const peakSeason = isPeakTravel(at);
  const allReservedNozomi = peakSeason && ALL_RESERVED_IN_PEAK.has(line);
  if (allReservedNozomi) base *= 0.35;
  else if (peakSeason) base *= 0.6;
  const last = stations.length - 1;
  // A train starts at either end of the line (through trains to/from neighbours aside).
  const origin = toIndex > fromIndex ? fromIndex === 0 : fromIndex === last;
  const station = stations[fromIndex]!;
  if (origin) base *= 1.25;
  else if (BUSY_INTERMEDIATE.has(station)) base *= 0.85;
  return {
    cars: cars.map((car) => ({ car, mu: clamp(base * (CAR_FACTOR[car] ?? 1), 0.03, 0.95) })),
    peakSeason,
    allReservedNozomi,
    origin,
  };
}
