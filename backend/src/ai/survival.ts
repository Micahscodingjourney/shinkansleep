import type { ShinkansenLineId as LineId } from "../types.js";
import type { CauseCategory } from "./cause.js";
import { type Incident, incidentDurationMin } from "./incidents.js";

/** Kaplan-Meier estimator: S(t) at each distinct event time (censored observations reduce the risk set only). */
export function kaplanMeier(durationsMin: number[], censored: boolean[]): { t: number[]; s: number[] } {
  const idx = durationsMin.map((d, i) => i).sort((a, b) => durationsMin[a]! - durationsMin[b]!);
  let atRisk = durationsMin.length;
  let s = 1;
  const t: number[] = [];
  const out: number[] = [];
  for (let i = 0; i < idx.length; ) {
    const d = durationsMin[idx[i]!]!;
    let events = 0;
    let removed = 0;
    while (i < idx.length && durationsMin[idx[i]!] === d) {
      if (!censored[idx[i]!]) events++;
      removed++;
      i++;
    }
    if (events > 0) {
      s *= 1 - events / atRisk;
      t.push(d);
      out.push(s);
    }
    atRisk -= removed;
  }
  return { t, s: out };
}

/** Smallest t with S(t) <= level, or null when the curve never gets there (heavy censoring). */
export function kmQuantile(km: { t: number[]; s: number[] }, level: number): number | null {
  for (let i = 0; i < km.t.length; i++) if (km.s[i]! <= level + 1e-12) return km.t[i]!;
  return null;
}

export interface ClearanceStats {
  n: number;
  medianMin: number | null;
  p25Min: number | null;
  p75Min: number | null;
  source: "line+cause" | "cause" | "all";
}

export const MIN_CLEARANCE_N = 10;

/** Typical clearance time (KM quantiles), backing off from line+cause to cause to all when n < 10. */
export function clearanceStats(incidents: readonly Incident[], q: { line: LineId; cause: CauseCategory }): ClearanceStats {
  const pools: [ClearanceStats["source"], (i: Incident) => boolean][] = [
    ["line+cause", (i) => i.line === q.line && i.cause === q.cause],
    ["cause", (i) => i.cause === q.cause],
    ["all", () => true],
  ];
  let chosen: { src: ClearanceStats["source"]; list: Incident[] } = { src: "all", list: [...incidents] };
  for (const [src, f] of pools) {
    const list = incidents.filter(f);
    if (list.length >= MIN_CLEARANCE_N) {
      chosen = { src, list };
      break;
    }
  }
  const km = kaplanMeier(chosen.list.map(incidentDurationMin), chosen.list.map((i) => i.censored));
  const r = (v: number | null) => (v === null ? null : Math.round(v));
  return { n: chosen.list.length, medianMin: r(kmQuantile(km, 0.5)), p25Min: r(kmQuantile(km, 0.75)), p75Min: r(kmQuantile(km, 0.25)), source: chosen.src };
}
