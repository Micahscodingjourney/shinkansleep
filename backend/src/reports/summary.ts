import { CROWD_REPORT_KINDS, type CrowdReport, type CrowdReportKind } from "../history/types.js";
import type { LineId } from "../types.js";

export const SUMMARY_WINDOW_MINUTES = 30;
export const SUMMARY_HALF_LIFE_MINUTES = 10;

/**
 * How much each kind counts as evidence of a disruption. "resumed" counts against it.
 * "crowded" is weak evidence (busy trains are normal at rush hour).
 */
export const DISRUPTION_WEIGHT: Record<CrowdReportKind, number> = { not_moving: 1, slow: 0.6, crowded: 0.2, resumed: -1 };

/** Weighted reports needed for evidence ≈ 0.63 (1 − 1/e). */
export const EVIDENCE_SCALE = 3;

export type EvidenceLevel = "none" | "weak" | "moderate" | "strong";

export interface ReportSummary {
  line: LineId;
  windowMinutes: number;
  halfLifeMinutes: number;
  /** Reports in the window (after keeping one per device and kind). */
  total: number;
  counts: Record<CrowdReportKind, number>;
  /** Σ 2^(−age/halfLife) per kind, rounded to 3 decimals. */
  weighted: Record<CrowdReportKind, number>;
  /** 0–1: 1 − exp(−max(0, Σ weight·kindWeight) / EVIDENCE_SCALE). Informational only. */
  evidence: number;
  level: EvidenceLevel;
  lastReportAt: string | null;
}

const zero = (): Record<CrowdReportKind, number> =>
  Object.fromEntries(CROWD_REPORT_KINDS.map((k) => [k, 0])) as Record<CrowdReportKind, number>;
const round3 = (x: number) => Math.round(x * 1000) / 1000;

export function evidenceLevel(evidence: number): EvidenceLevel {
  if (evidence < 0.2) return "none";
  if (evidence < 0.5) return "weak";
  if (evidence < 0.8) return "moderate";
  return "strong";
}

/**
 * Summarize crowd reports for one line over the last `windowMinutes` before `now`.
 *
 *  - Reports outside the window, for other lines, or from the future are ignored.
 *  - Only the latest report per (device, kind) counts, so one device cannot inflate a count.
 *  - Each report is weighted by exponential time decay w = 2^(−ageMinutes / halfLifeMinutes).
 *  - net = Σ w · DISRUPTION_WEIGHT[kind]; evidence = 1 − exp(−max(0, net) / EVIDENCE_SCALE).
 *
 * Crowd data never moves the alarm; official data always wins. This is a display hint.
 */
export function summarizeReports(
  reports: readonly CrowdReport[],
  line: LineId,
  now: Date,
  opts: { windowMinutes?: number; halfLifeMinutes?: number } = {},
): ReportSummary {
  const windowMinutes = opts.windowMinutes ?? SUMMARY_WINDOW_MINUTES;
  const halfLifeMinutes = opts.halfLifeMinutes ?? SUMMARY_HALF_LIFE_MINUTES;
  const nowMs = now.getTime();
  const fromMs = nowMs - windowMinutes * 60_000;

  const latest = new Map<string, CrowdReport>();
  for (const r of reports) {
    const at = Date.parse(r.receivedAt);
    if (r.line !== line || !(at >= fromMs && at <= nowMs)) continue;
    const key = `${r.deviceHash}|${r.kind}`;
    const prev = latest.get(key);
    if (!prev || Date.parse(prev.receivedAt) < at) latest.set(key, r);
  }

  const counts = zero();
  const weighted = zero();
  let net = 0;
  let last: number | null = null;
  for (const r of latest.values()) {
    const at = Date.parse(r.receivedAt);
    const ageMin = (nowMs - at) / 60_000;
    const w = Math.pow(2, -ageMin / halfLifeMinutes);
    counts[r.kind]++;
    weighted[r.kind] += w;
    net += w * DISRUPTION_WEIGHT[r.kind];
    if (last === null || at > last) last = at;
  }
  for (const k of CROWD_REPORT_KINDS) weighted[k] = round3(weighted[k]);
  const evidence = round3(1 - Math.exp(-Math.max(0, net) / EVIDENCE_SCALE));
  return {
    line,
    windowMinutes,
    halfLifeMinutes,
    total: latest.size,
    counts,
    weighted,
    evidence,
    level: evidenceLevel(evidence),
    lastReportAt: last === null ? null : new Date(last).toISOString(),
  };
}
