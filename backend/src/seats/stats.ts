/**
 * Rider seat reports as decayed sufficient statistics (no raw reports, no device ids are kept).
 *
 * A cell is (line, direction, boarding station, car, JST hour, day type) → (s, f, t): seat and
 * standing counts as of time t. Counts halve every `HALF_LIFE_DAYS`. Queries weight cells by
 * similarity: same station 1 (other stations 0.25, line level only), same hour 1, ±1 h 0.5,
 * same day type 1, other 0.2. Persisted as one JSON value in the key-value store.
 */
import type { KeyValueStore } from "../history/kv.js";
import type { LineId } from "../types.js";
import type { Counts } from "./model.js";
import type { DayType } from "./types.js";

export const HALF_LIFE_DAYS = 60;
export const KV_KEY = "seats:stats:v1";
export const MAX_CELLS = 20_000;
const DAY_MS = 86_400_000;

/** "asc" / "desc" along the line's station order, "?" when the report had no destination. */
export type CellDirection = "asc" | "desc" | "?";

export interface CellKey {
  line: LineId;
  dir: CellDirection;
  station: string;
  /** 0 = car unknown. */
  car: number;
  hour: number;
  day: DayType;
}

const encode = (k: CellKey) => [k.line, k.dir, k.station, k.car, k.hour, k.day].join("|");
function decode(key: string): CellKey | null {
  const [line, dir, station, car, hour, day] = key.split("|");
  if (!line || !dir || station === undefined || car === undefined || hour === undefined || (day !== "weekday" && day !== "holiday")) return null;
  return { line: line as LineId, dir: dir as CellDirection, station, car: Number(car), hour: Number(hour), day };
}

const decay = (ageMs: number) => Math.pow(2, -Math.max(0, ageMs) / (HALF_LIFE_DAYS * DAY_MS));

export interface SeatQuery {
  line: LineId;
  dir: "asc" | "desc";
  station: string;
  hour: number;
  day: DayType;
}

export interface CollectedCounts {
  cars: Map<number, Counts>;
  /** Line-level evidence without a usable car (other stations, unknown car or direction). */
  unassigned: Counts;
  /** Effective number of reports (sum of weights). */
  effective: number;
}

export class SeatStats {
  private cells = new Map<string, [number, number, number]>();
  private loaded: Promise<void> | null = null;
  private writing: Promise<void> = Promise.resolve();

  constructor(
    private readonly kv: KeyValueStore | null,
    private readonly logger: Pick<Console, "error"> = console,
  ) {}

  private load(): Promise<void> {
    this.loaded ??= (async () => {
      if (!this.kv) return;
      try {
        const v = await this.kv.get<{ v: number; cells: Record<string, [number, number, number]> }>(KV_KEY);
        if (v?.v === 1 && v.cells && typeof v.cells === "object") {
          for (const [k, c] of Object.entries(v.cells)) {
            if (Array.isArray(c) && c.length === 3 && c.every((x) => typeof x === "number" && Number.isFinite(x))) this.cells.set(k, c);
          }
        }
      } catch (err) {
        this.logger.error(`[seats] cannot load seat stats: ${(err as Error)?.message ?? err}`);
      }
    })();
    return this.loaded;
  }

  async add(key: CellKey, seated: boolean, at: Date): Promise<void> {
    await this.load();
    const k = encode(key);
    const t = at.getTime();
    const prev = this.cells.get(k);
    const w = prev ? decay(t - prev[2]) : 0;
    const s = (prev ? prev[0] * w : 0) + (seated ? 1 : 0);
    const f = (prev ? prev[1] * w : 0) + (seated ? 0 : 1);
    this.cells.delete(k); // re-insert: Map order ≈ least recently updated first
    this.cells.set(k, [s, f, Math.max(t, prev?.[2] ?? 0)]);
    while (this.cells.size > MAX_CELLS) this.cells.delete(this.cells.keys().next().value!);
    this.persist();
  }

  private persist(): void {
    if (!this.kv) return;
    const kv = this.kv;
    this.writing = this.writing
      .then(() => kv.put(KV_KEY, { v: 1, cells: Object.fromEntries(this.cells) }))
      .catch((err) => this.logger.error(`[seats] cannot save seat stats: ${(err as Error)?.message ?? err}`));
  }

  /** Waits for pending writes (tests, shutdown). */
  flush(): Promise<void> {
    return this.writing;
  }

  async collect(q: SeatQuery, now: Date, validCars: ReadonlySet<number>): Promise<CollectedCounts> {
    await this.load();
    const cars = new Map<number, Counts>();
    const unassigned: Counts = { s: 0, f: 0 };
    let effective = 0;
    for (const [k, [s, f, t]] of this.cells) {
      const c = decode(k);
      if (!c || c.line !== q.line) continue;
      if (c.dir !== "?" && c.dir !== q.dir) continue;
      const dh = Math.min(Math.abs(c.hour - q.hour), 24 - Math.abs(c.hour - q.hour));
      const hourW = dh === 0 ? 1 : dh === 1 ? 0.5 : 0;
      if (hourW === 0) continue;
      const dayW = c.day === q.day ? 1 : 0.2;
      const sameStation = c.station === q.station;
      const stationW = sameStation ? 1 : 0.25;
      const dirW = c.dir === "?" ? 0.5 : 1;
      const w = hourW * dayW * stationW * dirW * decay(now.getTime() - t);
      if (w <= 0) continue;
      effective += w * (s + f);
      if (sameStation && c.dir !== "?" && validCars.has(c.car)) {
        const prev = cars.get(c.car) ?? { s: 0, f: 0 };
        cars.set(c.car, { s: prev.s + w * s, f: prev.f + w * f });
      } else {
        unassigned.s += w * s;
        unassigned.f += w * f;
      }
    }
    return { cars, unassigned, effective };
  }
}
