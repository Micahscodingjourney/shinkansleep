import type { LineId } from "../types.js";
import type { TrainDelay, TrainDelaySource, TrainSnapshot } from "../providers/types.js";
import type { PositionsResponse, TrainPosition } from "./types.js";

/**
 * Live positions for the Tōkaidō and Sanyō Shinkansen, from JR Central's train_location_info.json
 * (every Nozomi/Hikari/Kodama/Mizuho/Sakura between Tokyo and Hakata, with its delay in minutes).
 *
 * No extra requests: JrCentralProvider already fetches that file for the line status and keeps the
 * per-train list (`latestTrains()`). This service asks the aggregator for a fresh status (60 s cache)
 * and projects the trains onto the iOS catalog lines.
 *
 * JR Central's semantics (checked on captured data): `atStation` = standing at that station;
 * `betweenStation` = left that station, heading to the next one in its direction. Bound "2" (下り,
 * odd numbers) runs Tokyo → Hakata = "ascending" in the catalog sequences, bound "1" the other way.
 *
 * Contract: the station arrays are exactly `StationCatalog.ownTrackSequences` for .tokaido and .sanyo
 * (test/positions.test.ts checks this against the Swift file).
 */
export const SHINKANSEN_POSITION_STATIONS = {
  tokaido: ["tokyo", "shinagawa", "shin-yokohama", "odawara", "atami", "mishima", "shin-fuji",
    "shizuoka", "kakegawa", "hamamatsu", "toyohashi", "mikawa-anjo", "nagoya",
    "gifu-hashima", "maibara", "kyoto", "shin-osaka"],
  sanyo: ["shin-osaka", "shin-kobe", "nishi-akashi", "himeji", "aioi", "okayama", "shin-kurashiki",
    "fukuyama", "shin-onomichi", "mihara", "higashi-hiroshima", "hiroshima", "shin-iwakuni",
    "tokuyama", "shin-yamaguchi", "asa", "shin-shimonoseki", "kokura", "hakata"],
} as const satisfies Partial<Record<LineId, readonly string[]>>;

export type ShinkansenPositionLine = keyof typeof SHINKANSEN_POSITION_STATIONS;
export const SHINKANSEN_POSITION_LINES = Object.keys(SHINKANSEN_POSITION_STATIONS) as ShinkansenPositionLine[];

export function isShinkansenPositionLine(line: string): line is ShinkansenPositionLine {
  return Object.prototype.hasOwnProperty.call(SHINKANSEN_POSITION_STATIONS, line);
}

/** Tokyo → Hakata, the order bound "2" runs in. */
const THROUGH: readonly string[] = [...SHINKANSEN_POSITION_STATIONS.tokaido, ...SHINKANSEN_POSITION_STATIONS.sanyo.slice(1)];

/** JR Central station id → catalog id (ids from the site's common/data/common_en.json). */
const CATALOG_ID: Record<string, string> = {
  "1": "tokyo", "2": "shinagawa", "3": "shin-yokohama", "4": "odawara", "5": "atami", "6": "mishima",
  "32": "shin-fuji", "7": "shizuoka", "33": "kakegawa", "8": "hamamatsu", "9": "toyohashi", "34": "mikawa-anjo",
  "10": "nagoya", "11": "gifu-hashima", "12": "maibara", "13": "kyoto", "15": "shin-osaka", "16": "shin-kobe",
  "17": "nishi-akashi", "18": "himeji", "19": "aioi", "20": "okayama", "21": "shin-kurashiki", "22": "fukuyama",
  "35": "shin-onomichi", "23": "mihara", "41": "higashi-hiroshima", "24": "hiroshima", "25": "shin-iwakuni",
  "26": "tokuyama", "27": "shin-yamaguchi", "42": "asa", "28": "shin-shimonoseki", "29": "kokura", "30": "hakata",
};

export function jrCentralCatalogStation(id: string | null): string | null {
  return id ? (CATALOG_ID[id] ?? null) : null;
}

/** Train data older than this is not shown (the status fetch is failing). */
const STALE_MS = 5 * 60_000;

function linesOf(from: string, to: string | null): ShinkansenPositionLine[] {
  return SHINKANSEN_POSITION_LINES.filter((l) => {
    const seq = SHINKANSEN_POSITION_STATIONS[l] as readonly string[];
    return seq.includes(from) && (to === null || seq.includes(to));
  });
}

/** One JR Central train → map positions (a train standing at Shin-Osaka shows on both lines). */
export function placeTrain(t: TrainDelay, observedAt: string): { line: ShinkansenPositionLine; position: TrainPosition }[] {
  const from = jrCentralCatalogStation(t.stationId);
  if (!from || t.position === null) return [];
  const i = THROUGH.indexOf(from);
  let to: string | null = null;
  if (t.position === "between") {
    if (t.direction === "unknown") return [];
    to = THROUGH[t.direction === "down" ? i + 1 : i - 1] ?? null;
    if (to === null) return []; // past a terminus: not a real segment
  }
  const direction = t.direction === "down" ? "ascending" : t.direction === "up" ? "descending" : "unknown";
  const label = t.trainName ? `${t.trainName} ${t.trainNumber}` : t.trainNumber;
  return linesOf(from, to).map((line) => ({
    line,
    position: { line, trainNumber: label, direction, fromStation: from, toStation: to, delaySec: t.delayMinutes * 60, observedAt },
  }));
}

/** GET /v1/positions/:line body for a Tōkaidō/Sanyō line from one JR Central snapshot. */
export function shinkansenPositions(line: ShinkansenPositionLine, snap: TrainSnapshot | null, now: Date): PositionsResponse {
  const fresh = snap !== null && now.getTime() - Date.parse(snap.fetchedAt) <= STALE_MS;
  const trains = fresh
    ? snap.trains.flatMap((t) => placeTrain(t, snap.fetchedAt)).filter((p) => p.line === line).map((p) => p.position)
    : [];
  return {
    line,
    observedAt: fresh ? snap.fetchedAt : now.toISOString(),
    source: "jrcentral",
    trains,
    stations: [...SHINKANSEN_POSITION_STATIONS[line]],
  };
}

export class ShinkansenPositionService {
  constructor(
    private readonly opts: {
      /** Refreshes the line statuses (and with them JR Central's train list) when its cache is stale. */
      refresh: () => Promise<unknown>;
      source: TrainDelaySource;
      now?: () => Date;
    },
  ) {}

  supports(line: string): line is ShinkansenPositionLine {
    return isShinkansenPositionLine(line);
  }

  /** Never throws: a failed refresh serves the last train list while it is fresh, else no trains. */
  async positions(line: string): Promise<PositionsResponse | null> {
    if (!this.supports(line)) return null;
    try {
      await this.opts.refresh();
    } catch {
      // fall through to whatever the provider has
    }
    return shinkansenPositions(line, this.opts.source.latestTrains(), (this.opts.now ?? (() => new Date()))());
  }
}
