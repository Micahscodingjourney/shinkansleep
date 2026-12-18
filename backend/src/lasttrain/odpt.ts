/**
 * Wave 2 (evening, docs/WAVE2.md §7): ODPT timetables for the last-train guardian.
 *
 * Parses `odpt:TrainTimetable` (one object per train, its stops in order) and
 * `odpt:StationTimetable` (one object per station / direction / calendar, its departures),
 * both from the published ODPT API v4 schema, into compact `TimetableTrain`s keyed by the app's
 * station slugs (`StationCatalog` ids, e.g. "akasaka-mitsuke") and line ids (`ShinkansenLine` raw
 * values, e.g. "metroGinza").
 *
 * Everything here fails soft: a malformed object is skipped, a non-array answer is empty.
 */
import { railwayToLine } from "../providers/odpt.js";
import { type FetchLike, USER_AGENT } from "../providers/types.js";

/** Minutes after 00:00 JST of the service day; after-midnight trains are ≥ 1440. */
export type ServiceMinute = number;

export interface TimetableStop {
  /** App station slug, e.g. "shibuya". */
  station: string;
  arr: ServiceMinute | null;
  dep: ServiceMinute | null;
}

export interface TimetableTrain {
  /** Unique within one load, e.g. "odpt.TrainTimetable:TokyoMetro.Ginza.A2341.Weekday". */
  id: string;
  /** App line id when known (`ShinkansenLine` raw value), else the ODPT railway id. */
  line: string;
  railway: string;
  calendar: string;
  trainNumber: string | null;
  direction: string | null;
  stops: TimetableStop[];
}

/** The railways the guardian knows how to load. `keyed` ones need ODPT_CONSUMER_KEY (api.odpt.org). */
export interface RailwaySource {
  railway: string;
  keyed: boolean;
}

export const LAST_TRAIN_RAILWAYS: readonly RailwaySource[] = [
  // Tokyo Metro (api.odpt.org, developer key)
  ...["Ginza", "Marunouchi", "MarunouchiBranch", "Hibiya", "Tozai", "Chiyoda", "Yurakucho", "Hanzomon", "Namboku", "Fukutoshin"].map((r) => ({
    railway: `odpt.Railway:TokyoMetro.${r}`,
    keyed: true,
  })),
  // Toei (keyless public centre)
  ...["Asakusa", "Mita", "Shinjuku", "Oedo"].map((r) => ({ railway: `odpt.Railway:Toei.${r}`, keyed: false })),
  // JR East Tokyo area, where the key's dataset publishes timetables
  ...["Yamanote", "ChuoRapid", "ChuoSobuLocal", "KeihinTohokuNegishi", "SaikyoKawagoe"].map((r) => ({
    railway: `odpt.Railway:JR-East.${r}`,
    keyed: true,
  })),
];

export const ODPT_API = "https://api.odpt.org/api/v4";
export const ODPT_PUBLIC_API = "https://api-public.odpt.org/api/v4";

/** Station slugs whose ODPT spelling does not turn into the app's slug by the camel-case rule. */
const STATION_ALIASES: Record<string, string> = {
  "haneda-airport-terminal1-2": "haneda-airport-t1-t2",
  "haneda-airport-terminal3": "haneda-airport-t3",
};

/** "odpt.Station:TokyoMetro.Ginza.AkasakaMitsuke" → "akasaka-mitsuke". null when it isn't a station id. */
export function stationSlug(odptStation: unknown): string | null {
  if (typeof odptStation !== "string" || !odptStation.startsWith("odpt.Station:")) return null;
  const last = odptStation.slice(odptStation.lastIndexOf(".") + 1);
  if (!last) return null;
  const slug = last
    .replace(/([a-z0-9])([A-Z])/g, "$1-$2")
    .replace(/_/g, "-")
    .toLowerCase();
  return STATION_ALIASES[slug] ?? slug;
}

/** "23:41" → 1421; null for anything else. */
export function parseClock(v: unknown): number | null {
  if (typeof v !== "string") return null;
  const m = /^(\d{1,2}):(\d{2})$/.exec(v.trim());
  if (!m) return null;
  const h = Number(m[1]);
  const min = Number(m[2]);
  if (h > 29 || min > 59) return null;
  return h * 60 + min;
}

/** Trains that start before this (03:00) belong to the previous service day. */
export const SERVICE_DAY_START_MIN = 3 * 60;

/**
 * Turns a train's clock times (in stop order) into service minutes: a first time before 03:00 is
 * after midnight, and a time that goes backwards rolled past midnight.
 */
export function monotoneServiceMinutes(clock: Array<number | null>): Array<number | null> {
  let offset = 0;
  let prev: number | null = null;
  return clock.map((t) => {
    if (t === null) return null;
    if (prev === null && t < SERVICE_DAY_START_MIN) offset = 1440;
    let v = t + offset;
    while (prev !== null && v < prev - 60) {
      offset += 1440;
      v = t + offset;
    }
    prev = v;
    return v;
  });
}

export type DayType = "weekday" | "saturday" | "holiday";

/** Does an `odpt:calendar` id run on a day of this type? Specific (one-off) calendars never match. */
export function calendarMatches(calendar: string, day: DayType): boolean {
  const c = calendar.replace(/^odpt\.Calendar:/, "");
  switch (c) {
    case "Weekday":
      return day === "weekday";
    case "SaturdayHoliday":
      return day === "saturday" || day === "holiday";
    case "Saturday":
      return day === "saturday";
    case "Holiday":
    case "Sunday":
    case "SundayHoliday":
      return day === "holiday";
    default:
      return false;
  }
}

type Obj = Record<string, unknown>;
const isObj = (v: unknown): v is Obj => typeof v === "object" && v !== null && !Array.isArray(v);
const str = (v: unknown): string | null => (typeof v === "string" && v.length > 0 ? v : null);

/** Only keep trains still running at or after this service minute (memory: the guardian is about the evening). */
export const EVENING_FROM_MIN = 17 * 60;

/** `odpt:TrainTimetable` array → trains. Unknown shapes are skipped. */
export function parseTrainTimetables(items: unknown, keepFrom: number = EVENING_FROM_MIN): TimetableTrain[] {
  if (!Array.isArray(items)) return [];
  const out: TimetableTrain[] = [];
  for (const raw of items) {
    if (!isObj(raw)) continue;
    const railway = str(raw["odpt:railway"]);
    const calendar = str(raw["odpt:calendar"]);
    const objects = raw["odpt:trainTimetableObject"];
    if (!railway || !calendar || !Array.isArray(objects)) continue;
    const stations: string[] = [];
    const arrClock: Array<number | null> = [];
    const depClock: Array<number | null> = [];
    let bad = false;
    for (const o of objects) {
      if (!isObj(o)) continue;
      const depStation = stationSlug(o["odpt:departureStation"]);
      const arrStation = stationSlug(o["odpt:arrivalStation"]);
      const station = depStation ?? arrStation;
      if (!station) continue;
      const dep = depStation ? parseClock(o["odpt:departureTime"]) : null;
      const arr = arrStation ? parseClock(o["odpt:arrivalTime"]) : null;
      if (dep === null && arr === null) {
        bad = true;
        break;
      }
      // An arrival object followed by a departure object for the same station is one stop.
      if (stations.length > 0 && stations[stations.length - 1] === station && depClock[depClock.length - 1] === null && dep !== null) {
        depClock[depClock.length - 1] = dep;
        continue;
      }
      stations.push(station);
      arrClock.push(arr);
      depClock.push(dep);
    }
    if (bad || stations.length < 2) continue;
    // Interleave arrival/departure per stop so the roll-over sees them in time order.
    const flat = monotoneServiceMinutes(stations.flatMap((_, i) => [arrClock[i] ?? null, depClock[i] ?? null]));
    const stops: TimetableStop[] = stations.map((station, i) => ({ station, arr: flat[2 * i] ?? null, dep: flat[2 * i + 1] ?? null }));
    const last = stops[stops.length - 1]!;
    if ((last.arr ?? last.dep ?? -1) < keepFrom) continue;
    const id = str(raw["owl:sameAs"]) ?? str(raw["@id"]) ?? `${railway}.${str(raw["odpt:trainNumber"]) ?? out.length}.${calendar}`;
    out.push({
      id,
      line: railwayToLine(railway) ?? railway,
      railway,
      calendar,
      trainNumber: str(raw["odpt:trainNumber"]),
      direction: str(raw["odpt:railDirection"]),
      stops,
    });
  }
  return out;
}

/**
 * `odpt:StationTimetable` array → trains, by joining every station's departures on the train
 * (`odpt:train`, else railway + direction + calendar + `odpt:trainNumber`). The fallback when a
 * railway publishes station timetables but no train timetables. Station timetables list
 * departures only, so a train's terminal stop is missing: it can't be the leg that arrives at a
 * terminus (the planner then finds nothing rather than something wrong).
 */
export function trainsFromStationTimetables(items: unknown, keepFrom: number = EVENING_FROM_MIN): TimetableTrain[] {
  if (!Array.isArray(items)) return [];
  const byTrain = new Map<string, { railway: string; calendar: string; direction: string | null; trainNumber: string | null; stops: Array<{ station: string; clock: number }> }>();
  for (const raw of items) {
    if (!isObj(raw)) continue;
    const railway = str(raw["odpt:railway"]);
    const calendar = str(raw["odpt:calendar"]);
    const station = stationSlug(raw["odpt:station"]);
    const direction = str(raw["odpt:railDirection"]);
    const objects = raw["odpt:stationTimetableObject"];
    if (!railway || !calendar || !station || !Array.isArray(objects)) continue;
    for (const o of objects) {
      if (!isObj(o)) continue;
      const clock = parseClock(o["odpt:departureTime"]);
      const trainNumber = str(o["odpt:trainNumber"]);
      const key = str(o["odpt:train"]) ? `${str(o["odpt:train"])}|${calendar}` : trainNumber ? `${railway}|${direction}|${calendar}|${trainNumber}` : null;
      if (clock === null || !key) continue;
      let t = byTrain.get(key);
      if (!t) {
        t = { railway, calendar, direction, trainNumber, stops: [] };
        byTrain.set(key, t);
      }
      t.stops.push({ station, clock });
    }
  }
  const out: TimetableTrain[] = [];
  for (const [key, t] of byTrain) {
    if (t.stops.length < 2) continue;
    // Order by time; shift after-midnight clocks so 23:50 comes before 00:10.
    const lateEvening = t.stops.some((s) => s.clock >= 20 * 60);
    const ordered = t.stops
      .map((s) => ({ station: s.station, min: lateEvening && s.clock < SERVICE_DAY_START_MIN ? s.clock + 1440 : s.clock }))
      .sort((a, b) => a.min - b.min);
    const allEarly = ordered.every((s) => s.min < SERVICE_DAY_START_MIN);
    const stops: TimetableStop[] = ordered.map((s) => {
      const m = allEarly ? s.min + 1440 : s.min;
      return { station: s.station, arr: m, dep: m };
    });
    if ((stops[stops.length - 1]!.dep ?? -1) < keepFrom) continue;
    out.push({
      id: key,
      line: railwayToLine(t.railway) ?? t.railway,
      railway: t.railway,
      calendar: t.calendar,
      trainNumber: t.trainNumber,
      direction: t.direction,
      stops,
    });
  }
  return out;
}

/** Loads one railway's evening trains from ODPT. Throws on HTTP/JSON errors (the service catches). */
export async function fetchRailwayTrains(
  fetchImpl: FetchLike,
  source: RailwaySource,
  consumerKey: string | null,
  signal?: AbortSignal,
): Promise<TimetableTrain[]> {
  if (source.keyed && !consumerKey) return [];
  const base = source.keyed ? ODPT_API : ODPT_PUBLIC_API;
  const get = async (type: string): Promise<unknown> => {
    const u = new URL(`${base}/${type}`);
    u.searchParams.set("odpt:railway", source.railway);
    if (source.keyed && consumerKey) u.searchParams.set("acl:consumerKey", consumerKey);
    const res = await fetchImpl(u.toString(), { headers: { "User-Agent": USER_AGENT, Accept: "application/json" }, signal });
    if (!res.ok) throw new Error(`ODPT ${type} HTTP ${res.status} for ${source.railway}`);
    return (await res.json()) as unknown;
  };
  const trains = parseTrainTimetables(await get("odpt:TrainTimetable").catch(() => []));
  if (trains.length > 0) return trains;
  return trainsFromStationTimetables(await get("odpt:StationTimetable"));
}
