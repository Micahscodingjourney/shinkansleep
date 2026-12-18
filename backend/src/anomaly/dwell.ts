/**
 * Robust dwell / run-time statistics per segment for the stall detector (docs/WAVE2.md section 2, J (a)).
 *
 * A "segment state" is one raw ODPT position state of a train in one direction: standing at a station
 * (`from|`) or running between two (`from|to`). For each we keep the most recent observed durations per JST
 * hour band and flag a train as stalled when it has been in the same state for longer than
 * `median + k · 1.4826 · MAD` (MAD scaled to σ under normality), with floors that absorb the poll
 * quantization (durations are measured between ~60 s snapshots).
 */

export const MAD_SCALE = 1.4826;
/** Samples needed in a cell before its own threshold is used. */
export const MIN_SAMPLES = 8;
/** Most recent samples kept per cell. */
export const MAX_SAMPLES = 20;
/** The threshold is at least the median plus this (one poll interval and a half). */
export const MIN_MARGIN_SEC = 90;
/** and never below this. */
export const MIN_THRESHOLD_SEC = 150;
/** Durations above this are not learned (outages, layovers the feed did not mark). */
export const MAX_LEARN_SEC = 30 * 60;
/**
 * Cold-start thresholds (no history for the segment yet). Standing at a station is only flagged after 8 min,
 * running between stations after 6 min: both are far above normal Tokyo dwell and run times, so a cold start
 * can miss early signals but does not invent them.
 */
export const PRIOR_THRESHOLD_SEC = { atStation: 480, between: 360 } as const;

/**
 * JST hour bands: 0 = night/early (20:00-07:00), 1 = morning peak (07-10), 2 = day (10-17), 3 = evening peak
 * (17-20). The spec asks for "segment and hour"; bands pool hours with similar operation so that each cell
 * fills within days instead of weeks, and keep the stored state small.
 */
export function hourBand(t: number): 0 | 1 | 2 | 3 {
  const h = new Date(t + 9 * 3_600_000).getUTCHours();
  if (h >= 7 && h < 10) return 1;
  if (h >= 10 && h < 17) return 2;
  if (h >= 17 && h < 20) return 3;
  return 0;
}

export function median(xs: readonly number[]): number {
  if (!xs.length) return NaN;
  const s = [...xs].sort((a, b) => a - b);
  const m = s.length >> 1;
  return s.length % 2 ? s[m]! : (s[m - 1]! + s[m]!) / 2;
}

/** Median absolute deviation around `med` (unscaled). */
export function mad(xs: readonly number[], med = median(xs)): number {
  return median(xs.map((x) => Math.abs(x - med)));
}

/** median + k · 1.4826 · MAD, floored (see MIN_MARGIN_SEC / MIN_THRESHOLD_SEC). */
export function robustThreshold(samples: readonly number[], k: number): number {
  const med = median(samples);
  const spread = MAD_SCALE * mad(samples, med);
  return Math.max(med + k * spread, med + MIN_MARGIN_SEC, MIN_THRESHOLD_SEC);
}

export interface DwellThreshold {
  thresholdSec: number;
  /** Typical duration (median of the cell used), seconds; null for the prior. */
  medianSec: number | null;
  n: number;
  source: "band" | "all" | "prior";
}

interface Cell {
  bands: [number[], number[], number[], number[]];
}

/** Serialized form for the kv store: segment key → per-band duration arrays (whole seconds). */
export type DwellStatsJson = Record<string, [number[], number[], number[], number[]]>;

export class DwellStats {
  private readonly cells = new Map<string, Cell>();
  constructor(readonly k: number) {}

  get size(): number {
    return this.cells.size;
  }

  record(segment: string, t: number, durationSec: number): void {
    if (!(durationSec > 0) || durationSec > MAX_LEARN_SEC) return;
    let cell = this.cells.get(segment);
    if (!cell) {
      cell = { bands: [[], [], [], []] };
      this.cells.set(segment, cell);
    }
    const arr = cell.bands[hourBand(t)];
    arr.push(Math.round(durationSec));
    if (arr.length > MAX_SAMPLES) arr.splice(0, arr.length - MAX_SAMPLES);
  }

  /**
   * Stall threshold for a segment state at time t: its own hour band when it has MIN_SAMPLES, else all bands
   * pooled, else the cold-start prior.
   */
  threshold(segment: string, t: number, atStation: boolean): DwellThreshold {
    const cell = this.cells.get(segment);
    if (cell) {
      const band = cell.bands[hourBand(t)];
      if (band.length >= MIN_SAMPLES) return { thresholdSec: robustThreshold(band, this.k), medianSec: median(band), n: band.length, source: "band" };
      const all = cell.bands.flat();
      if (all.length >= MIN_SAMPLES) return { thresholdSec: robustThreshold(all, this.k), medianSec: median(all), n: all.length, source: "all" };
    }
    return { thresholdSec: atStation ? PRIOR_THRESHOLD_SEC.atStation : PRIOR_THRESHOLD_SEC.between, medianSec: null, n: 0, source: "prior" };
  }

  toJSON(): DwellStatsJson {
    const out: DwellStatsJson = {};
    for (const [k, c] of this.cells) out[k] = c.bands;
    return out;
  }

  load(json: unknown): void {
    if (!json || typeof json !== "object") return;
    for (const [k, v] of Object.entries(json as Record<string, unknown>)) {
      if (!Array.isArray(v) || v.length !== 4) continue;
      const bands = v.map((b) => (Array.isArray(b) ? b.filter((x): x is number => typeof x === "number" && x > 0).slice(-MAX_SAMPLES) : [])) as Cell["bands"];
      this.cells.set(k, { bands });
    }
  }
}
