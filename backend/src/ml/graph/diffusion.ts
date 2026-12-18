import type { LineId } from "../../types.js";
import type { Network } from "./network.js";
import { type EdgeKind, HORIZONS_MIN, TARGET_DELAY_MIN } from "./types.js";

/**
 * Transparent diffusion baseline, served until a trained GNN passes the backtest gate.
 *
 * Delay "mass" starts on every line that is delayed (>= 10 min) or suspended now, with a severity
 * s = 1 (suspended), min(1, max(0.4, delay / 30)) (delayed with minutes) or 0.5 (delayed, no number). It spreads
 * between lines along the network's cross-line edges, multiplied by the edge's transmission (through-running
 * 0.6, in-station transfer 0.25, walking transfer 0.12), at most one hop per 15 minutes of horizon (3 hops
 * max), and decays with time like the source delay itself: persistence rho(h) = exp(-h / tau), tau = 45 min
 * (delay) or 120 min (suspension). For line L and horizon h:
 *
 *   own(h)    = rho_L(h) if L is delayed now, else 0          ("delayed now persists")
 *   spread(h) = max over delayed M != L and paths M -> L of <= hops(h) edges of  s_M rho_M(h) prod transmission
 *   p(h)      = 1 - (1 - prior_L(h)) (1 - own(h)) (1 - spread(h))
 *
 * prior_L(h) is the line's base rate of a 10+ minute delay at that time (the empirical prior). Every constant is
 * a hand-set prior, documented here and in docs/AI.md section 14; nothing is fitted.
 */

export const TRANSMISSION: Record<EdgeKind, number> = { through: 0.6, transfer: 0.25, walk: 0.12, line: 0 };
export const TAU_DELAY_MIN = 45;
export const TAU_SUSPENDED_MIN = 120;
export const MAX_HOPS = 3;

export interface LineNow {
  kind: "normal" | "notice" | "delayed" | "suspended" | "unknown";
  delayMinutes: number | null;
}

export interface Upstream {
  line: LineId;
  delayMin: number | null;
  via: string;
  /** s_M * prod transmission (before time decay), for ordering. */
  strength: number;
}

export function isDelayedNow(s: LineNow | undefined): boolean {
  if (!s) return false;
  if (s.kind === "suspended") return true;
  if (s.kind !== "delayed") return false;
  return s.delayMinutes === null || s.delayMinutes >= TARGET_DELAY_MIN;
}

export function severity(s: LineNow | undefined): number {
  if (!s || !isDelayedNow(s)) return 0;
  if (s.kind === "suspended") return 1;
  if (s.delayMinutes === null) return 0.5;
  return Math.min(1, Math.max(0.4, s.delayMinutes / 30));
}

export function persistence(s: LineNow | undefined, hMin: number): number {
  if (!s || !isDelayedNow(s)) return 0;
  return Math.exp(-hMin / (s.kind === "suspended" ? TAU_SUSPENDED_MIN : TAU_DELAY_MIN));
}

export const hopsFor = (hMin: number) => Math.max(1, Math.min(MAX_HOPS, Math.floor(hMin / 15)));

/**
 * Best path strengths from every delayed source line to every other line within `maxHops` hops:
 * result[target] = list of {source, strength, via, hops} (best per source).
 */
export function reach(net: Network, sources: number[], maxHops: number): Map<number, { source: number; strength: number; via: string; hops: number }[]> {
  const out = new Map<number, { source: number; strength: number; via: string; hops: number }[]>();
  for (const src of sources) {
    // best[line] = {strength, via (station on that line where the delay arrives), hops}
    const best = new Map<number, { strength: number; via: string; hops: number }>();
    let frontier = new Map<number, number>([[src, 1]]);
    for (let hop = 1; hop <= maxHops && frontier.size; hop++) {
      const next = new Map<number, number>();
      for (const [from, str] of frontier) {
        for (const link of net.lineLinks.get(from) ?? []) {
          if (link.to === src) continue;
          const s = str * TRANSMISSION[link.kind];
          if (s <= 0) continue;
          const prev = best.get(link.to);
          if (!prev || s > prev.strength + 1e-12) {
            best.set(link.to, { strength: s, via: link.via, hops: hop });
            next.set(link.to, s);
          }
        }
      }
      frontier = next;
    }
    for (const [to, b] of best) {
      const list = out.get(to) ?? [];
      list.push({ source: src, ...b });
      out.set(to, list);
    }
  }
  return out;
}

export interface DiffusionResult {
  /** p[line][horizon] in network line order. */
  p: number[][];
  upstream: Upstream[][];
}

/** `now`: current state per line; `prior(li, hMin)`: base rate of a 10+ min delay. */
export function diffuse(net: Network, now: ReadonlyMap<LineId, LineNow>, prior: (li: number, hMin: number) => number): DiffusionResult {
  const states = net.lines.map((l) => now.get(l));
  const sources = states.flatMap((s, i) => (isDelayedNow(s) ? [i] : []));
  const paths = reach(net, sources, MAX_HOPS);
  const p = net.lines.map((_, li) =>
    HORIZONS_MIN.map((h) => {
      const own = persistence(states[li], h);
      let spread = 0;
      for (const r of paths.get(li) ?? []) {
        if (r.hops > hopsFor(h)) continue;
        spread = Math.max(spread, severity(states[r.source]) * persistence(states[r.source], h) * r.strength);
      }
      const base = Math.min(1, Math.max(0, prior(li, h)));
      return 1 - (1 - base) * (1 - own) * (1 - spread);
    }),
  );
  const upstream = net.lines.map((_, li) =>
    (paths.get(li) ?? [])
      .map((r) => {
        const s = states[r.source]!;
        return {
          line: net.lines[r.source]!,
          delayMin: s.kind === "delayed" && s.delayMinutes !== null ? Math.round(s.delayMinutes) : null,
          via: r.via,
          strength: severity(s) * r.strength,
        };
      })
      .sort((a, b) => b.strength - a.strength || a.line.localeCompare(b.line))
      .slice(0, 5),
  );
  return { p, upstream };
}
