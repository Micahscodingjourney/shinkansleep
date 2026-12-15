import type { KeyValueStore } from "../history/kv.js";
import type { CrowdReport as StoredReport, LineObservation } from "../history/types.js";
import type { LineId, LineStatus } from "../types.js";

/**
 * Crowd fusion (docs/AI.md section 9): log-odds evidence pooling of rider reports with the official status,
 * weighted by each reporter's Beta-Bernoulli reliability and time decay, one vote per reporter, a cap on
 * total crowd influence, and badges only from established reporters. Crowd data never extends sleep.
 */
export type FusionKind = "delayed" | "stopped" | "normal";

export interface CrowdReport {
  line: LineId;
  kind: FusionKind;
  observedAt: Date;
  /** Anonymous reporter id (the stored deviceHash). */
  reporter: string;
}

/** Beta(1 + agree, 1 + disagree). */
export interface ReporterReputation {
  reporter: string;
  agree: number;
  disagree: number;
}

export interface CrowdBelief {
  line: LineId;
  /** Fused P(line disrupted) from the official prior plus clamped crowd evidence. */
  pDisrupted: number;
  officialPrior: number;
  crowdLogOdds: number;
  /** Distinct established reporters with weight >= 0.2. */
  effectiveReporters: number;
  badge: "none" | "riders_report_delays" | "riders_report_normal";
}

export const LR: Record<FusionKind, number> = { stopped: 6, delayed: 4, normal: 3 };
export const HALF_LIFE_MIN = 10;
export const MAX_AGE_MIN = 45;
export const CROWD_CLAMP = 2.5;
export const MIN_WEIGHT = 0.2;
export const BADGE_MIN_REPORTERS = 3;
/** Reports from devices without App Attest count half (App Attest is not enabled yet). */
export const UNATTESTED_FACTOR = 0.5;
/** A reporter needs this many scored reports before counting towards a badge. */
export const ESTABLISHED_MIN_SCORED = 3;
export const MUTE_MIN_SCORED = 10;
export const MUTE_BELOW = 0.2;

const logit = (p: number) => Math.log(p / (1 - p));
const sigmoid = (z: number) => 1 / (1 + Math.exp(-z));

/** The app's report kinds mapped to fusion evidence; "crowded" says nothing about delays. */
export function toFusionReport(r: StoredReport): CrowdReport | null {
  const kind: FusionKind | null = r.kind === "not_moving" ? "stopped" : r.kind === "slow" ? "delayed" : r.kind === "resumed" ? "normal" : null;
  return kind ? { line: r.line, kind, observedAt: new Date(r.receivedAt), reporter: r.deviceHash } : null;
}

export function reliability(rep: ReporterReputation | undefined): number {
  const a = rep?.agree ?? 0;
  const d = rep?.disagree ?? 0;
  if (a + d >= MUTE_MIN_SCORED && (1 + a) / (2 + a + d) < MUTE_BELOW) return 0;
  return (1 + a) / (2 + a + d);
}

export function fuseCrowd(
  official: Pick<LineStatus, "line" | "kind">,
  nowcastP10: number | null,
  reports: readonly CrowdReport[],
  rep: ReadonlyMap<string, ReporterReputation>,
  now: Date,
  opts: { attested?: (reporter: string) => boolean } = {},
): CrowdBelief {
  const prior =
    official.kind === "delayed" || official.kind === "suspended" ? 0.97 : official.kind === "unknown" ? 0.2 : Math.min(0.97, Math.max(0.01, nowcastP10 ?? 0.03));
  // One vote per reporter: the latest report for this line within the window.
  const latest = new Map<string, CrowdReport>();
  for (const r of reports) {
    if (r.line !== official.line) continue;
    const age = (now.getTime() - r.observedAt.getTime()) / 60_000;
    if (age < 0 || age > MAX_AGE_MIN) continue;
    const prev = latest.get(r.reporter);
    if (!prev || prev.observedAt < r.observedAt) latest.set(r.reporter, r);
  }
  let sum = 0;
  let effective = 0;
  for (const r of latest.values()) {
    const age = (now.getTime() - r.observedAt.getTime()) / 60_000;
    const re = rep.get(r.reporter);
    const w = reliability(re) * (opts.attested?.(r.reporter) ? 1 : UNATTESTED_FACTOR) * Math.pow(0.5, age / HALF_LIFE_MIN);
    sum += (r.kind === "normal" ? -1 : 1) * w * Math.log(LR[r.kind]);
    const scored = (re?.agree ?? 0) + (re?.disagree ?? 0);
    if (w >= MIN_WEIGHT && scored >= ESTABLISHED_MIN_SCORED) effective++;
  }
  const crowd = Math.max(-CROWD_CLAMP, Math.min(CROWD_CLAMP, sum));
  const pDisrupted = sigmoid(logit(prior) + crowd);
  // Badges read the crowd evidence on its own (neutral prior): "riders say X", always labelled unconfirmed.
  const pCrowd = sigmoid(crowd);
  const officialDisrupted = official.kind === "delayed" || official.kind === "suspended";
  let badge: CrowdBelief["badge"] = "none";
  if (effective >= BADGE_MIN_REPORTERS) {
    if (!officialDisrupted && pCrowd >= 0.6) badge = "riders_report_delays";
    else if (officialDisrupted && pCrowd < 0.3) badge = "riders_report_normal";
  }
  const r3 = (v: number) => Math.round(v * 1000) / 1000;
  return { line: official.line, pDisrupted: r3(pDisrupted), officialPrior: r3(prior), crowdLogOdds: r3(crowd), effectiveReporters: effective, badge };
}

/** Was the line disrupted at any point in [from, to]? null when the recorder has no known state then. */
export function officialDisruptedBetween(rows: readonly LineObservation[], from: number, to: number): boolean | null {
  const states: LineObservation[] = [];
  let carried: LineObservation | null = null;
  for (const r of rows) {
    const t = Date.parse(r.observedAt);
    if (t <= from) carried = r;
    else if (t <= to) states.push(r);
    else break;
  }
  if (carried && from - Date.parse(carried.observedAt) <= 75 * 60_000) states.unshift(carried);
  const known = states.filter((r) => r.kind !== "unknown");
  if (!known.length) return null;
  return known.some((r) => r.kind === "delayed" || r.kind === "suspended");
}

/** Score reports against the settled official status (the 30 min after each report): agree / disagree. */
export function scoreReports(
  reports: readonly CrowdReport[],
  linesByLine: ReadonlyMap<LineId, readonly LineObservation[]>,
  rep: Map<string, ReporterReputation>,
  settleMin = 30,
): { scored: number; skipped: number } {
  let scored = 0;
  let skipped = 0;
  for (const r of reports) {
    const t = r.observedAt.getTime();
    const disrupted = officialDisruptedBetween(linesByLine.get(r.line) ?? [], t, t + settleMin * 60_000);
    if (disrupted === null) {
      skipped++;
      continue;
    }
    const claimsDisrupted = r.kind !== "normal";
    const cur = rep.get(r.reporter) ?? { reporter: r.reporter, agree: 0, disagree: 0 };
    if (claimsDisrupted === disrupted) cur.agree++;
    else cur.disagree++;
    rep.set(r.reporter, cur);
    scored++;
  }
  return { scored, skipped };
}

export const REPUTATION_KEY = "ai:crowd:reputation:v1";
export const MAX_REPUTATION_ENTRIES = 100_000;

interface StoredReputation {
  scoredThrough: string | null;
  reporters: Record<string, [number, number]>;
}

/** Reputation persisted in the kv store, with a watermark so each report is scored once. */
export class ReputationStore {
  private cache: { at: number; map: Map<string, ReporterReputation>; scoredThrough: string | null } | null = null;
  constructor(private readonly kv: KeyValueStore, private readonly ttlMs = 10 * 60_000) {}

  async load(now = Date.now()): Promise<{ map: Map<string, ReporterReputation>; scoredThrough: string | null }> {
    if (this.cache && now - this.cache.at < this.ttlMs) return this.cache;
    const s = (await this.kv.get<StoredReputation>(REPUTATION_KEY)) ?? { scoredThrough: null, reporters: {} };
    const map = new Map(Object.entries(s.reporters).map(([k, [a, d]]) => [k, { reporter: k, agree: a, disagree: d }]));
    this.cache = { at: now, map, scoredThrough: s.scoredThrough };
    return this.cache;
  }

  async save(map: Map<string, ReporterReputation>, scoredThrough: string, now = Date.now()): Promise<void> {
    let entries = [...map.values()];
    if (entries.length > MAX_REPUTATION_ENTRIES) entries = entries.sort((a, b) => b.agree + b.disagree - (a.agree + a.disagree)).slice(0, MAX_REPUTATION_ENTRIES);
    const reporters: Record<string, [number, number]> = {};
    for (const e of entries) reporters[e.reporter] = [e.agree, e.disagree];
    await this.kv.put(REPUTATION_KEY, { scoredThrough, reporters } satisfies StoredReputation);
    this.cache = { at: now, map: new Map(entries.map((e) => [e.reporter, e])), scoredThrough };
  }
}
