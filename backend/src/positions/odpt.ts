import { railwayToLine } from "../providers/odpt.js";
import type { LineId } from "../types.js";
import { catalogStation, isPositionLine, LOOP_LINES, normalizeStationName, POSITION_STATIONS, type PositionLineId } from "./stations.js";
import type { PositionDirection, TrackedTrain } from "./types.js";

/**
 * ODPT v4 `odpt:Train` (train location) and `odpt:Railway` (station order) parsing, and the projection of an
 * ODPT position onto the iOS catalog line (docs/WAVE2.md section 2).
 *
 * Schema (https://developer.odpt.org/documents, "odpt:Train"): `owl:sameAs`, `odpt:railway`,
 * `odpt:railDirection`, `odpt:trainNumber`, `odpt:fromStation`, `odpt:toStation` (null when at a station),
 * `odpt:delay` (seconds), `odpt:originStation[]`, `odpt:destinationStation[]`, `dc:date`.
 * Anything else is skipped: parsers never throw on a malformed item, only on a non-array body.
 */

export interface RawTrain {
  /** "TokyoMetro.Ginza" (prefix "odpt.Railway:" removed). */
  railway: string;
  line: PositionLineId;
  trainNumber: string;
  /** Operator station ids with the "odpt.Station:" prefix removed. */
  fromStation: string;
  toStation: string | null;
  /** Last segment of odpt:railDirection, e.g. "TokyoMetro.Asakusa", "Inbound", "InnerLoop". */
  railDirection: string | null;
  delaySec: number | null;
  /** dc:date in epoch ms, NaN when missing. */
  date: number;
  origin: string[];
  destination: string[];
}

export interface RailwayInfo {
  railway: string;
  line: PositionLineId;
  /** Stations in ascending odpt:index order (prefix removed). */
  order: string[];
  ascending: string | null;
  descending: string | null;
}

const station = (s: unknown): string | null => (typeof s === "string" && s ? s.replace(/^odpt\.Station:/, "") : null);
const stations = (v: unknown): string[] =>
  (Array.isArray(v) ? v : v ? [v] : []).map((x) => station(x)).filter((x): x is string => x !== null);
const railDir = (s: unknown) => (typeof s === "string" && s ? s.replace(/^odpt\.RailDirection:/, "") : null);

/** Parse an `odpt:Train` array. Unknown railways and malformed items are skipped. */
export function parseOdptTrains(body: unknown): RawTrain[] {
  if (!Array.isArray(body)) throw new Error("ODPT odpt:Train: expected an array");
  const out: RawTrain[] = [];
  for (const item of body as Record<string, unknown>[]) {
    if (!item || typeof item !== "object") continue;
    const railwayId = item["odpt:railway"];
    if (typeof railwayId !== "string") continue;
    const line = railwayToLine(railwayId);
    if (!line || !isPositionLine(line)) continue;
    const from = station(item["odpt:fromStation"]);
    const num = item["odpt:trainNumber"];
    if (!from || typeof num !== "string" || !num) continue;
    const delay = item["odpt:delay"];
    out.push({
      railway: railwayId.replace(/^odpt\.Railway:/, ""),
      line,
      trainNumber: num,
      fromStation: from,
      toStation: station(item["odpt:toStation"]),
      railDirection: railDir(item["odpt:railDirection"]),
      delaySec: typeof delay === "number" && Number.isFinite(delay) ? Math.max(0, Math.round(delay)) : null,
      date: typeof item["dc:date"] === "string" ? Date.parse(item["dc:date"] as string) : NaN,
      origin: stations(item["odpt:originStation"]),
      destination: stations(item["odpt:destinationStation"]),
    });
  }
  return out;
}

/** Parse an `odpt:Railway` array (station order and the two rail directions). */
export function parseOdptRailways(body: unknown): RailwayInfo[] {
  if (!Array.isArray(body)) throw new Error("ODPT odpt:Railway: expected an array");
  const out: RailwayInfo[] = [];
  for (const item of body as Record<string, unknown>[]) {
    if (!item || typeof item !== "object") continue;
    const id = item["owl:sameAs"];
    if (typeof id !== "string") continue;
    const line = railwayToLine(id);
    if (!line || !isPositionLine(line)) continue;
    const order = Array.isArray(item["odpt:stationOrder"]) ? (item["odpt:stationOrder"] as Record<string, unknown>[]) : [];
    const sorted = order
      .filter((o) => o && typeof o["odpt:index"] === "number" && typeof o["odpt:station"] === "string")
      .sort((a, b) => (a["odpt:index"] as number) - (b["odpt:index"] as number))
      .map((o) => station(o["odpt:station"])!)
      .filter(Boolean);
    if (sorted.length < 2) continue;
    out.push({
      railway: id.replace(/^odpt\.Railway:/, ""),
      line,
      order: sorted,
      ascending: railDir(item["odpt:ascendingRailDirection"]),
      descending: railDir(item["odpt:descendingRailDirection"]),
    });
  }
  return out;
}

/**
 * JR East direction names (normalized) → +1 ascending / -1 descending along the catalog order, used when no
 * `odpt:Railway` data is available. Metro and Toei name directions after a terminal station instead, which is
 * resolved through the catalog.
 */
const OUT_IN = { outbound: 1, inbound: -1 } as const;
const N_S = { northbound: -1, southbound: 1 } as const;
const DIRECTION_HINTS: Partial<Record<PositionLineId, Record<string, 1 | -1>>> = {
  yamanote: { innerloop: 1, outerloop: -1 },
  keihinTohoku: N_S,
  saikyo: { ...N_S, inbound: 1, outbound: -1 },
  shonanShinjuku: N_S,
  uenoTokyo: N_S,
  tokaidoLine: OUT_IN,
  yokosuka: OUT_IN,
  chuoRapid: OUT_IN,
  chuoSobuLocal: { eastbound: 1, westbound: -1 },
  sobuRapid: OUT_IN,
  keiyo: OUT_IN,
  musashino: OUT_IN,
  nambu: OUT_IN,
  yokohamaLine: OUT_IN,
  jobanRapid: OUT_IN,
  jobanLocal: OUT_IN,
  utsunomiya: OUT_IN,
  takasaki: OUT_IN,
};

interface RailwayGeometry {
  /** Operator station id → fractional catalog index. */
  pos: Map<string, number>;
  /** +1 when ascending odpt:index runs along the catalog order, -1 against it, 0 unknown. */
  orient: 1 | -1 | 0;
  ascending: string | null;
  descending: string | null;
}

/** Geometry of one catalog line: where every operator station sits on the catalog's station list. */
export class LineGeometry {
  readonly stations: readonly string[];
  readonly n: number;
  readonly loop: boolean;
  private readonly index = new Map<string, number>();
  private readonly railways = new Map<string, RailwayGeometry>();

  constructor(readonly line: PositionLineId) {
    this.stations = POSITION_STATIONS[line];
    this.n = this.stations.length;
    this.loop = LOOP_LINES.has(line);
    this.stations.forEach((s, i) => this.index.set(s, i));
  }

  /** Station-order data from odpt:Railway; lets stations missing from the catalog be placed between neighbours. */
  addRailway(r: RailwayInfo): void {
    const mapped = r.order.map((s) => {
      const c = catalogStation(this.line, s);
      return c === null ? null : this.index.get(c)!;
    });
    const pos = new Map<string, number>();
    let orientSum = 0;
    let prevIdx: number | null = null;
    for (let j = 0; j < r.order.length; j++) {
      const c = mapped[j];
      if (c !== null && c !== undefined) {
        pos.set(r.order[j]!, c);
        if (prevIdx !== null) orientSum += Math.sign(this.delta(prevIdx, c));
        prevIdx = c;
        continue;
      }
      // Interpolate between the nearest catalog stations on either side (along this railway's order).
      let j1 = j - 1;
      while (j1 >= 0 && mapped[j1] == null) j1--;
      let j2 = j + 1;
      while (j2 < r.order.length && mapped[j2] == null) j2++;
      if (j1 < 0 || j2 >= r.order.length) continue; // beyond the catalog's ends: not shown
      const c1 = mapped[j1]!;
      const d = this.delta(c1, mapped[j2]!);
      pos.set(r.order[j]!, this.wrap(c1 + (d * (j - j1)) / (j2 - j1)));
    }
    const orient = orientSum > 0 ? 1 : orientSum < 0 ? -1 : 0;
    this.railways.set(r.railway, { pos, orient, ascending: r.ascending, descending: r.descending });
  }

  get hasRailwayData(): boolean {
    return this.railways.size > 0;
  }

  /** Signed shortest move from a to b along the line (loops wrap). */
  delta(a: number, b: number): number {
    let d = b - a;
    if (this.loop) {
      if (d > this.n / 2) d -= this.n;
      else if (d < -this.n / 2) d += this.n;
    }
    return d;
  }

  wrap(p: number): number {
    return this.loop ? ((p % this.n) + this.n) % this.n : p;
  }

  /** Fractional catalog index of an operator station, null when it cannot be placed. */
  posOf(railway: string, odptStation: string): number | null {
    const c = catalogStation(this.line, odptStation);
    if (c !== null) return this.index.get(c)!;
    return this.railways.get(railway)?.pos.get(odptStation) ?? null;
  }

  private directionHint(railway: string, rd: string | null, pos: number): 1 | -1 | 0 {
    if (!rd) return 0;
    const g = this.railways.get(railway);
    if (g && g.orient !== 0) {
      if (rd === g.ascending) return g.orient;
      if (rd === g.descending) return (-g.orient) as 1 | -1;
    }
    const hint = DIRECTION_HINTS[this.line]?.[normalizeStationName(rd)];
    if (hint) return hint;
    // Metro / Toei: the direction is named after its terminal, e.g. "TokyoMetro.Asakusa".
    const terminal = catalogStation(this.line, rd);
    if (terminal !== null && !this.loop) {
      const d = this.index.get(terminal)! - pos;
      return d > 0 ? 1 : d < 0 ? -1 : 0;
    }
    return 0;
  }

  /**
   * Place an ODPT train on the catalog line. Returns null when neither of its stations can be placed (branch
   * lines, stations beyond the catalog's ends without odpt:Railway data).
   */
  project(raw: RawTrain, fetchedAt: number, prevDir: 1 | -1 | 0 = 0): TrackedTrain | null {
    const pFrom = this.posOf(raw.railway, raw.fromStation);
    const pTo = raw.toStation ? this.posOf(raw.railway, raw.toStation) : null;
    const atStation = raw.toStation === null;
    let pos: number;
    let dir: 1 | -1 | 0 = 0;
    if (atStation) {
      if (pFrom === null) return null;
      pos = pFrom;
    } else if (pFrom !== null && pTo !== null) {
      const d = this.delta(pFrom, pTo);
      pos = this.wrap(pFrom + d / 2);
      if (d !== 0) dir = d > 0 ? 1 : -1;
    } else if (pFrom !== null || pTo !== null) {
      pos = (pFrom ?? pTo)!;
    } else return null;

    const destPositions = raw.destination.map((s) => this.posOf(raw.railway, s)).filter((p): p is number => p !== null);
    const destPos = destPositions.length ? destPositions[destPositions.length - 1]! : null;
    if (dir === 0 && destPos !== null && !this.loop && Math.abs(destPos - pos) > 1e-9) dir = destPos > pos ? 1 : -1;
    if (dir === 0) dir = this.directionHint(raw.railway, raw.railDirection, pos);
    if (dir === 0) dir = prevDir;
    // Running with only one end placeable: a quarter station past the known end (or before it).
    if (!atStation && (pFrom === null || pTo === null) && dir !== 0) pos = this.wrap(pFrom !== null ? pos + 0.25 * dir : pos - 0.25 * dir);
    if (!this.loop) pos = Math.min(this.n - 1, Math.max(0, pos));

    const atEnd = !this.loop && (pos <= 1e-9 || pos >= this.n - 1 - 1e-9);
    const terminal = atStation && (raw.destination.includes(raw.fromStation) || raw.origin.includes(raw.fromStation) || atEnd);

    // Catalog segment for the public position.
    let fromStation: string;
    let toStation: string | null;
    const rounded = Math.round(pos);
    if (Math.abs(pos - rounded) < 1e-9) {
      const k = this.wrap(rounded);
      fromStation = this.stations[k]!;
      toStation = atStation || dir === 0 ? null : this.neighbour(k, dir);
    } else {
      const lo = this.wrap(Math.floor(pos));
      const hi = this.wrap(Math.floor(pos) + 1);
      fromStation = this.stations[dir === -1 ? hi : lo]!;
      toStation = this.stations[dir === -1 ? lo : hi]!;
    }

    const direction: PositionDirection = dir === 1 ? "ascending" : dir === -1 ? "descending" : "unknown";
    const observedAt = new Date(Number.isFinite(raw.date) ? Math.min(raw.date, fetchedAt) : fetchedAt).toISOString();
    return {
      key: `${raw.railway}|${raw.trainNumber}`,
      position: { line: raw.line as LineId, trainNumber: raw.trainNumber, direction, fromStation, toStation, delaySec: raw.delaySec, observedAt },
      pos,
      dir,
      atStation,
      stateKey: `${raw.fromStation}|${raw.toStation ?? ""}`,
      destPos,
      terminal,
    };
  }

  private neighbour(k: number, dir: 1 | -1): string | null {
    const j = k + dir;
    if (this.loop) return this.stations[this.wrap(j)]!;
    return j >= 0 && j < this.n ? this.stations[j]! : null;
  }
}
