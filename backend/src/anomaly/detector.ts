import type { LineId } from "../types.js";
import type { LineSnapshot, TrackedTrain } from "../positions/types.js";
import type { DwellStats } from "./dwell.js";

/**
 * Per-line early trouble detector (docs/WAVE2.md section 2, J): consumes consecutive position snapshots and
 * computes, per direction,
 *  (a) stalls: trains in the same position state for longer than the robust dwell threshold of that segment;
 *  (b) headway gaps: time since a train last reached a station against that station's running median headway
 *      (timetable-free), only where a train is still coming;
 * as features for the logistic combiner in `model.ts`.
 */

export interface LineShape {
  line: LineId;
  stations: readonly string[];
  loop: boolean;
}

/** Snapshots further apart than this break continuity (no durations learned, gaps not measured across it). */
export const MAX_POLL_GAP_MS = 210_000;
/** Passages kept per station and direction. */
const MAX_PASSAGES = 12;
/** Headways older than this do not enter the running median. */
const HEADWAY_WINDOW_MS = 90 * 60_000;
/** Headways needed at a station before its gap is judged. */
export const MIN_HEADWAYS = 4;
/** Headway floor for the gap ratio (seconds): very frequent lines do not turn a 4-min wait into a big ratio. */
export const MIN_HEADWAY_SEC = 120;
/** A move of more than this many stations between two snapshots is a data glitch, not a passage. */
const MAX_JUMP = 4;

export interface StallCandidate {
  train: TrackedTrain;
  elapsedSec: number;
  thresholdSec: number;
  medianSec: number | null;
  ratio: number;
}

export interface GapCandidate {
  /** Catalog index of the station nobody reached for long. */
  station: number;
  sinceSec: number;
  medianHeadwaySec: number;
  ratio: number;
  /** The next train that should reach it. */
  upstream: TrackedTrain;
}

export interface DirectionFeatures {
  dir: 1 | -1;
  /** log(worst elapsed / threshold), clipped to [0, 2]; 0 when nothing exceeds its threshold. */
  stall: number;
  /** Trains over their threshold in this direction, capped at 5. */
  nStalled: number;
  /** log(worst time since last train / median headway), clipped to [0, 3]. */
  gap: number;
  worstStall: StallCandidate | null;
  worstGap: GapCandidate | null;
}

interface TrainState {
  stateKey: string;
  since: number;
  /** True when the state was entered between two observed snapshots (so its duration is measurable). */
  exact: boolean;
  pos: number;
  dir: 1 | -1 | 0;
  train: TrackedTrain;
}

const clip = (x: number, lo: number, hi: number) => Math.min(hi, Math.max(lo, x));

export class LineDetector {
  readonly n: number;
  private readonly trains = new Map<string, TrainState>();
  /** `${dir}|${station}` → passage times (ms), oldest first. */
  private readonly passages = new Map<string, number[]>();
  private lastT = 0;
  private continuousSince = 0;

  constructor(readonly shape: LineShape, private readonly dwell: DwellStats) {
    this.n = shape.stations.length;
  }

  /** Key of a segment state in the dwell statistics. */
  segmentKey(t: Pick<TrackedTrain, "dir" | "stateKey">): string {
    return `${this.shape.line}|${t.dir}|${t.stateKey}`;
  }

  /** Time of the last snapshot (ms), 0 before the first. */
  get lastSnapshotAt(): number {
    return this.lastT;
  }

  private delta(a: number, b: number): number {
    let d = b - a;
    if (this.shape.loop) {
      if (d > this.n / 2) d -= this.n;
      else if (d < -this.n / 2) d += this.n;
    }
    return d;
  }

  private wrap(i: number): number {
    return this.shape.loop ? ((i % this.n) + this.n) % this.n : i;
  }

  /**
   * Feed one snapshot. `learn` adds completed state durations to the dwell statistics (off while a signal is
   * active or the official status is not normal, so disruptions do not teach the detector that they are normal).
   */
  ingest(snap: LineSnapshot, opts: { learn: boolean } = { learn: true }): void {
    const t = snap.t;
    if (this.lastT && t <= this.lastT) return;
    const continuous = this.lastT > 0 && t - this.lastT <= MAX_POLL_GAP_MS;
    if (!continuous) {
      this.continuousSince = t;
      for (const s of this.trains.values()) s.exact = false;
    }
    const seen = new Set<string>();
    for (const tr of snap.trains) {
      if (seen.has(tr.key)) continue;
      seen.add(tr.key);
      const prev = this.trains.get(tr.key);
      if (!prev) {
        this.trains.set(tr.key, { stateKey: tr.stateKey, since: t, exact: false, pos: tr.pos, dir: tr.dir, train: tr });
        continue;
      }
      if (continuous && tr.dir !== 0) this.recordPassages(prev.pos, tr.pos, tr.dir, t);
      if (prev.stateKey !== tr.stateKey) {
        if (opts.learn && prev.exact && continuous && !prev.train.terminal) {
          this.dwell.record(this.segmentKey(prev.train), t, (t - prev.since) / 1000);
        }
        prev.stateKey = tr.stateKey;
        prev.since = t;
        prev.exact = continuous;
      }
      prev.pos = tr.pos;
      prev.dir = tr.dir;
      prev.train = tr;
    }
    for (const [key, s] of [...this.trains]) {
      if (seen.has(key)) continue;
      // A train that vanishes just before its destination arrived there between the two snapshots.
      const dest = s.train.destPos;
      if (continuous && s.dir !== 0 && dest !== null && Math.abs(this.delta(s.pos, dest)) <= 1 + 1e-9) this.recordPassages(s.pos, dest, s.dir, t);
      this.trains.delete(key);
    }
    this.lastT = t;
  }

  private recordPassages(from: number, to: number, dir: 1 | -1, t: number): void {
    const d = this.delta(from, to);
    if (d === 0 || Math.sign(d) !== dir || Math.abs(d) > MAX_JUMP) return;
    const end = from + d;
    const first = dir === 1 ? Math.floor(from) + 1 : Math.ceil(from) - 1;
    for (let s = first; dir === 1 ? s <= end + 1e-9 : s >= end - 1e-9; s += dir) {
      const station = this.wrap(s);
      if (station < 0 || station >= this.n) continue;
      const key = `${dir}|${station}`;
      const list = this.passages.get(key) ?? [];
      list.push(t);
      while (list.length > MAX_PASSAGES || (list.length && t - list[0]! > 2 * HEADWAY_WINDOW_MS)) list.shift();
      this.passages.set(key, list);
    }
  }

  /** Features for both directions at the time of the last snapshot. */
  features(): DirectionFeatures[] {
    return ([1, -1] as const).map((dir) => this.directionFeatures(dir));
  }

  private directionFeatures(dir: 1 | -1): DirectionFeatures {
    const t = this.lastT;
    // (a) stalls
    let worstStall: StallCandidate | null = null;
    let nStalled = 0;
    for (const s of this.trains.values()) {
      if (s.dir !== dir || s.train.terminal) continue;
      const elapsedSec = (t - Math.max(s.since, this.continuousSince)) / 1000;
      if (elapsedSec <= 0) continue;
      const th = this.dwell.threshold(this.segmentKey(s.train), t, s.train.atStation);
      const ratio = elapsedSec / th.thresholdSec;
      if (ratio > 1) nStalled++;
      if (!worstStall || ratio > worstStall.ratio) worstStall = { train: s.train, elapsedSec, thresholdSec: th.thresholdSec, medianSec: th.medianSec, ratio };
    }

    // (b) headway gaps
    let worstGap: GapCandidate | null = null;
    for (let station = 0; station < this.n; station++) {
      // The last station in this direction is where trains end and vanish from the feed: not judged.
      if (!this.shape.loop && station === (dir === 1 ? this.n - 1 : 0)) continue;
      const times = this.passages.get(`${dir}|${station}`);
      if (!times || times.length < MIN_HEADWAYS + 1) continue;
      const last = times[times.length - 1]!;
      if (last < this.continuousSince) continue;
      const hw: number[] = [];
      for (let i = 1; i < times.length; i++) if (t - times[i]! <= HEADWAY_WINDOW_MS) hw.push((times[i]! - times[i - 1]!) / 1000);
      if (hw.length < MIN_HEADWAYS) continue;
      hw.sort((a, b) => a - b);
      const med = hw.length % 2 ? hw[hw.length >> 1]! : (hw[hw.length / 2 - 1]! + hw[hw.length / 2]!) / 2;
      const sinceSec = (t - last) / 1000;
      const ratio = sinceSec / Math.max(med, MIN_HEADWAY_SEC);
      if (ratio <= 1 || (worstGap && ratio <= worstGap.ratio)) continue;
      const upstream = this.nextTrainTowards(station, dir);
      if (!upstream) continue; // end of service, or every train turns back before this station
      worstGap = { station, sinceSec, medianHeadwaySec: med, ratio, upstream };
    }

    return {
      dir,
      stall: worstStall && worstStall.ratio > 1 ? clip(Math.log(worstStall.ratio), 0, 2) : 0,
      nStalled: Math.min(5, nStalled),
      gap: worstGap ? clip(Math.log(worstGap.ratio), 0, 3) : 0,
      worstStall: worstStall && worstStall.ratio > 1 ? worstStall : null,
      worstGap,
    };
  }

  /** Nearest train in `dir` that is before `station` and whose destination is at or beyond it. */
  private nextTrainTowards(station: number, dir: 1 | -1): TrackedTrain | null {
    let best: TrackedTrain | null = null;
    let bestDist = Infinity;
    for (const s of this.trains.values()) {
      if (s.dir !== dir) continue;
      let dist = dir === 1 ? station - s.pos : s.pos - station;
      if (this.shape.loop) dist = ((dist % this.n) + this.n) % this.n;
      if (dist <= 1e-9) continue;
      const dest = s.train.destPos;
      if (dest !== null && !this.shape.loop && (dir === 1 ? dest < station - 1e-9 : dest > station + 1e-9)) continue;
      if (dist < bestDist) {
        bestDist = dist;
        best = s.train;
      }
    }
    return best;
  }
}
