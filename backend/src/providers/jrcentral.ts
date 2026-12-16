import { z } from "zod";
import type { LineId, LineStatus, LineStatusKind } from "../types.js";
import type { FetchLike, StatusProvider, TrainDelay, TrainDelaySource, TrainSnapshot } from "./types.js";
import { fetchJson } from "./http.js";
import { clean, extractDelayMinutes } from "./text.js";

/**
 * JR Central "Tokaido Shinkansen Customer Service" (traininfo.jr-central.co.jp/shinkansen/).
 * The official page is a static shell that loads these JSON files:
 *  - service_status.json       disruptions by section (status 1 = delay, 2 = suspended)
 *  - train_location_info.json  every train between Tokyo and Hakata with its delay in minutes
 *  - suspension_info.json      cancelled / cut-short trains (incl. Kyushu through trains)
 *  - ti01_ja.json              the free-text message shown on the Japanese page
 * Covers Tōkaidō fully; Sanyō and Kyūshū as a secondary source (JR West / JR Kyushu run those).
 */
export const JR_CENTRAL_BASE = "https://traininfo.jr-central.co.jp/shinkansen/var/train_info/";

/** Station ids from the site's common/data/common_en.json. */
const STATION_NAMES: Record<string, string> = {
  "1": "Tokyo", "2": "Shinagawa", "3": "Shin-Yokohama", "4": "Odawara", "5": "Atami", "6": "Mishima",
  "32": "Shin-Fuji", "7": "Shizuoka", "33": "Kakegawa", "8": "Hamamatsu", "9": "Toyohashi", "34": "Mikawa-Anjo",
  "10": "Nagoya", "11": "Gifu-Hashima", "12": "Maibara", "13": "Kyoto", "15": "Shin-Osaka", "16": "Shin-Kobe",
  "17": "Nishi-Akashi", "18": "Himeji", "19": "Aioi", "20": "Okayama", "21": "Shin-Kurashiki", "22": "Fukuyama",
  "35": "Shin-Onomichi", "23": "Mihara", "41": "Higashi-Hiroshima", "24": "Hiroshima", "25": "Shin-Iwakuni",
  "26": "Tokuyama", "27": "Shin-Yamaguchi", "42": "Asa", "28": "Shin-Shimonoseki", "29": "Kokura", "30": "Hakata",
  "46": "Shin-Tosu", "47": "Kurume", "48": "Chikugo-Funagoya", "49": "Shin-Omuta", "50": "Shin-Tamana",
  "51": "Kumamoto", "52": "Shin-Yatsushiro", "53": "Shin-Minamata", "54": "Izumi", "55": "Sendai", "56": "Kagoshima-Chuo",
};
const TOKAIDO = new Set(["1", "2", "3", "4", "5", "6", "32", "7", "33", "8", "9", "34", "10", "11", "12", "13", "15"]);
const SANYO = new Set(["16", "17", "18", "19", "20", "21", "22", "35", "23", "41", "24", "25", "26", "27", "42", "28", "29", "30"]);
const KYUSHU = new Set(["46", "47", "48", "49", "50", "51", "52", "53", "54", "55", "56"]);
/** Train type codes that carry passengers (Nozomi, Hikari, Kodama, Mizuho, Sakura, Tsubame). */
const COMMERCIAL = new Set(["1", "2", "6", "10", "11", "12"]);

/**
 * Service names by train type code. Inferred from train-number ranges in captured data
 * (Nozomi 1–99/200–399, Hikari 500–699, Kodama 700–899…); best effort, used for labels only.
 */
const TRAIN_NAMES: Record<string, string> = { "6": "Nozomi", "1": "Hikari", "2": "Kodama", "10": "Mizuho", "11": "Sakura", "12": "Tsubame" };
/** train_location_info bounds: "1" = up (上り, towards Tokyo, even numbers), "2" = down (下り, odd numbers). */
const BOUND_DIRECTION: Record<string, "up" | "down"> = { "1": "up", "2": "down" };

/** A line counts as delayed when the typical (median) running train is at least this late. */
const MEDIAN_DELAY_THRESHOLD = 5;

type CentralLine = "tokaido" | "sanyo" | "kyushu";

function lineOfStation(id: string): CentralLine | null {
  if (TOKAIDO.has(id)) return "tokaido";
  if (SANYO.has(id)) return "sanyo";
  if (KYUSHU.has(id)) return "kyushu";
  return null;
}
const name = (id: string) => STATION_NAMES[id] ?? `station ${id}`;

const trainSchema = z.object({ train: z.string(), trainNumber: z.string(), delay: z.number().nullable().optional() }).passthrough();
const stationTrains = z.array(z.object({ station: z.string(), trains: z.array(trainSchema) }));
const boundsSchema = z.object({ bounds: z.record(z.string(), stationTrains) });

export const serviceStatusSchema = z.object({
  serviceStatusInfo: z.object({
    serviceStatusIsEnabled: z.boolean(),
    data: z.array(
      z.object({
        status: z.union([z.number(), z.string()]).nullable().optional(),
        station: z.object({ start: z.union([z.string(), z.number()]), end: z.union([z.string(), z.number()]) }).nullable().optional(),
        direction: z.union([z.string(), z.number()]).nullable().optional(),
      }).passthrough(),
    ),
  }),
});
export const trainLocationSchema = z.object({
  trainLocationInfo: z.object({ atStation: boundsSchema, betweenStation: boundsSchema }),
});
export const suspensionSchema = z.object({
  suspensionInfo: z.object({
    bounds: z.record(
      z.string(),
      z.array(z.object({
        train: z.string(),
        trainNumber: z.string(),
        partFlag: z.boolean().optional(),
        stopSection: z.object({ start: z.string(), end: z.string() }).nullable().optional(),
      }).passthrough()),
    ),
  }),
});
export const pageMessageSchema = z.object({
  screen: z.object({ message: z.string().nullable().optional() }).passthrough(),
});

export interface JrCentralData {
  serviceStatus: unknown;
  trainLocation: unknown;
  suspension: unknown;
  /** ti01_ja.json; optional, only adds wording. */
  pageMessage?: unknown;
}

function median(xs: number[]): number {
  const s = [...xs].sort((a, b) => a - b);
  const m = Math.floor(s.length / 2);
  return s.length % 2 ? s[m]! : (s[m - 1]! + s[m]!) / 2;
}
function stripHtml(s: string): string {
  return clean(s.replace(/<br\s*\/?>/gi, " ").replace(/<[^>]+>/g, " "));
}

/**
 * Turn JR Central's JSON into statuses for Tōkaidō (always), Sanyō (always, secondary to JR West)
 * and Kyūshū (only when through trains are cut short there). Throws on unexpected shapes so the
 * aggregator fails safe to "unknown".
 */
export function parseJrCentral(data: JrCentralData, fetchedAt: Date): LineStatus[] {
  const service = serviceStatusSchema.parse(data.serviceStatus).serviceStatusInfo;
  const loc = trainLocationSchema.parse(data.trainLocation).trainLocationInfo;
  const susp = suspensionSchema.parse(data.suspension).suspensionInfo;
  const pageMsgRaw = data.pageMessage ? pageMessageSchema.safeParse(data.pageMessage) : null;
  const pageMsg = pageMsgRaw?.success && pageMsgRaw.data.screen.message ? stripHtml(pageMsgRaw.data.screen.message) : null;
  const at = fetchedAt.toISOString();

  // 1. Running-train delays per line. A train is counted once even if listed twice.
  const delays: Record<CentralLine, Map<string, number>> = { tokaido: new Map(), sanyo: new Map(), kyushu: new Map() };
  for (const part of [loc.atStation, loc.betweenStation]) {
    for (const [bound, stations] of Object.entries(part.bounds)) {
      for (const st of stations) {
        const line = lineOfStation(st.station);
        if (!line) continue;
        for (const t of st.trains) {
          if (!COMMERCIAL.has(t.train) || typeof t.delay !== "number") continue;
          delays[line].set(`${bound}:${t.train}:${t.trainNumber}`, t.delay);
        }
      }
    }
  }

  // 2. Announced disruptions per line (status 1 = delay, 2 = suspended).
  const announced: Record<CentralLine, { kind: "delayed" | "suspended"; text: string }[]> = { tokaido: [], sanyo: [], kyushu: [] };
  if (service.serviceStatusIsEnabled) {
    for (const d of service.data) {
      const status = String(d.status ?? "");
      const kind = status === "2" ? "suspended" : status === "1" ? "delayed" : null;
      if (!kind) continue;
      const start = d.station ? String(d.station.start) : null;
      const end = d.station ? String(d.station.end) : null;
      const lines = new Set<CentralLine>();
      for (const id of [start, end]) {
        const l = id ? lineOfStation(id) : null;
        if (l) lines.add(l);
      }
      if (!lines.size) lines.add("tokaido"); // no section given: whole-line announcement
      const where = start && end ? ` between ${name(start)} and ${name(end)}` : "";
      const text = `${kind === "suspended" ? "Service suspended" : "Delays"}${where}`;
      for (const l of lines) announced[l].push({ kind, text });
    }
  }

  // 3. Cancelled or cut-short trains per line.
  const cut: Record<CentralLine, { count: number; sections: Set<string> }> = {
    tokaido: { count: 0, sections: new Set() }, sanyo: { count: 0, sections: new Set() }, kyushu: { count: 0, sections: new Set() },
  };
  for (const trains of Object.values(susp.bounds)) {
    for (const t of trains) {
      if (!COMMERCIAL.has(t.train) || !t.stopSection) continue;
      const l = lineOfStation(t.stopSection.start) ?? lineOfStation(t.stopSection.end);
      if (!l) continue;
      cut[l].count++;
      cut[l].sections.add(`${name(t.stopSection.start)}–${name(t.stopSection.end)}`);
    }
  }

  const build = (line: CentralLine): LineStatus | null => {
    const ds = [...delays[line].values()];
    const ann = announced[line];
    const c = cut[line];
    const typical = ds.length ? Math.round(median(ds)) : null;
    const worst = ds.length ? Math.max(...ds) : null;
    const parts: string[] = [];
    let kind: LineStatusKind;
    let delayMinutes: number | null = null;

    if (ann.some((a) => a.kind === "suspended")) {
      kind = "suspended";
    } else if (ann.length || (typical !== null && typical >= MEDIAN_DELAY_THRESHOLD)) {
      kind = "delayed";
      const fromText = line === "tokaido" && pageMsg ? extractDelayMinutes(pageMsg) : null;
      delayMinutes = typical !== null && typical >= MEDIAN_DELAY_THRESHOLD ? typical : fromText;
    } else if (c.count > 0) {
      kind = "notice";
    } else if (ds.length) {
      kind = "normal";
    } else {
      // Nothing running (night) and nothing announced: JR Central only says "operating as usual".
      if (line !== "tokaido") return null;
      kind = "normal";
    }

    parts.push(...ann.map((a) => a.text));
    if (kind === "normal") parts.push("Operating normally");
    if (typical !== null && ds.length) {
      parts.push(`${ds.length} trains running; typical delay ${typical} min, longest ${worst} min`);
    }
    if (c.count) parts.push(`${c.count} train${c.count > 1 ? "s" : ""} cancelled or cut short (${[...c.sections].join(", ")})`);
    if (line === "tokaido" && pageMsg) parts.push(pageMsg);

    return { line, kind, delayMinutes, message: parts.join(". "), source: "jrcentral", fetchedAt: at };
  };

  const out: LineStatus[] = [];
  const tokaido = build("tokaido");
  if (tokaido) out.push(tokaido);
  const sanyo = build("sanyo");
  if (sanyo) out.push(sanyo);
  // Kyushu: JR Central only sees through trains, so only report when they are cut short there.
  if (cut.kyushu.count > 0) {
    out.push({
      line: "kyushu",
      kind: "notice",
      delayMinutes: null,
      message: `${cut.kyushu.count} through train${cut.kyushu.count > 1 ? "s" : ""} from the Sanyō Shinkansen cancelled or cut short (${[...cut.kyushu.sections].join(", ")}). Check JR Kyushu for details.`,
      source: "jrcentral",
      fetchedAt: at,
    });
  }
  return out;
}

/**
 * Every running passenger train in train_location_info.json with its delay and position. A train
 * listed twice (at a station and between stations) is kept once (first sighting wins). Trains
 * without a numeric delay or outside the Tōkaidō/Sanyō/Kyūshū station list are skipped.
 * Throws on an unexpected shape, like parseJrCentral.
 */
export function parseJrCentralTrains(trainLocation: unknown): TrainDelay[] {
  const loc = trainLocationSchema.parse(trainLocation).trainLocationInfo;
  const seen = new Map<string, TrainDelay>();
  for (const [position, part] of [["at", loc.atStation], ["between", loc.betweenStation]] as const) {
    for (const [bound, stations] of Object.entries(part.bounds)) {
      for (const st of stations) {
        const line = lineOfStation(st.station);
        if (!line) continue;
        for (const t of st.trains) {
          if (!COMMERCIAL.has(t.train) || typeof t.delay !== "number") continue;
          const key = `${bound}:${t.train}:${t.trainNumber}`;
          if (seen.has(key)) continue;
          seen.set(key, {
            line,
            operator: "jrcentral",
            trainType: t.train,
            trainName: TRAIN_NAMES[t.train] ?? null,
            trainNumber: t.trainNumber,
            direction: BOUND_DIRECTION[bound] ?? "unknown",
            delayMinutes: t.delay,
            stationId: st.station,
            stationName: STATION_NAMES[st.station] ?? null,
            position,
          });
        }
      }
    }
  }
  return [...seen.values()];
}

export class JrCentralProvider implements StatusProvider, TrainDelaySource {
  readonly name = "jrcentral";
  readonly lines: readonly LineId[] = ["tokaido", "sanyo", "kyushu"];
  private trains: TrainSnapshot | null = null;

  constructor(
    private readonly fetchImpl: FetchLike = fetch,
    private readonly base: string = JR_CENTRAL_BASE,
    private readonly now: () => Date = () => new Date(),
  ) {}

  async fetchStatuses(signal?: AbortSignal): Promise<LineStatus[]> {
    const get = (f: string) => fetchJson(this.fetchImpl, `${this.base}${f}.json`, "JR Central", signal);
    const [serviceStatus, trainLocation, suspension, pageMessage] = await Promise.all([
      get("service_status"),
      get("train_location_info"),
      get("suspension_info"),
      get("ti01_ja").catch(() => undefined),
    ]);
    const fetchedAt = this.now();
    const statuses = parseJrCentral({ serviceStatus, trainLocation, suspension, pageMessage }, fetchedAt);
    // Side channel for the history recorder; never affects the statuses above.
    try {
      this.trains = { fetchedAt: fetchedAt.toISOString(), trains: parseJrCentralTrains(trainLocation) };
    } catch {
      this.trains = null;
    }
    return statuses;
  }

  /** Per-train delays from the most recent successful fetch, or null before the first one. */
  latestTrains(): TrainSnapshot | null {
    return this.trains;
  }
}
