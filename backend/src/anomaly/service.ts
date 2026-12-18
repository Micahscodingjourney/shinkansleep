import type { StatusAggregator } from "../aggregator.js";
import { fuseCrowd, MAX_AGE_MIN, ReputationStore, toFusionReport } from "../ai/crowd.js";
import type { KeyValueStore } from "../history/kv.js";
import { LOOP_LINES, POSITION_STATIONS, type PositionLineId, stationName } from "../positions/stations.js";
import type { LineSnapshot } from "../positions/types.js";
import type { ReportStore } from "../reports/store.js";
import type { LineId, LineStatus } from "../types.js";
import { type DirectionFeatures, LineDetector } from "./detector.js";
import { DwellStats } from "./dwell.js";
import { type AnomalyModel, ANOMALY_MODEL, EMIT_P, fuseProbability, sensorLogit, signalKind } from "./model.js";

/** GET /v1/anomalies/:line `signal` (docs/WAVE2.md section 2, J). Informational only, never moves an alarm. */
export interface AnomalySignal {
  /** Calibrated P(disruption), 2 decimals. */
  p: number;
  kind: "stalled" | "gap";
  /** Catalog station ids. A train stalled at a station has from == to. */
  segment: { from: string; to: string };
  /** Minutes the train has not moved (stalled) or since a train last reached the station (gap). */
  sinceMin: number;
  /** English sentences built from the numbers above (the app shows them under the card). */
  evidence: string[];
  label: "unofficial";
}

export interface AnomalyResponse {
  line: LineId;
  generatedAt: string;
  signal: AnomalySignal | null;
}

export interface AnomalyServiceDeps {
  aggregator: Pick<StatusAggregator, "getAll">;
  reports?: ReportStore | null;
  kv?: KeyValueStore | null;
  /** Wakes devices watching the line (PushScheduler.pushSignal). Returns pushes sent. */
  pushSignal?: (line: LineId, signal: { kind: AnomalySignal["kind"]; p: number }) => Promise<number>;
  model?: AnomalyModel;
  now?: () => number;
  logger?: Pick<Console, "log" | "warn">;
}

export const DWELL_KV_KEY = "anomaly:dwell:v1";
/** Evaluations older than this are not served (the feed stopped): signal null. */
const STALE_MS = 3 * 60_000;
const PERSIST_EVERY_MS = 30 * 60_000;
/** A new push for the same line only after this long, even if the signal changes. */
const PUSH_COOLDOWN_MS = 20 * 60_000;
/** The crowd can add at most 2.5 to the logit (ai/crowd.ts clamp); below this the official/crowd lookups are skipped. */
const CROWD_MAX = 2.5;

/**
 * Runs the per-line detectors on every position snapshot, fuses the sensor evidence with the crowd's
 * reliability-weighted log-odds, keeps the latest signal per line and pushes devices on a new one.
 */
export class AnomalyService {
  private readonly dwell: DwellStats;
  private readonly detectors = new Map<LineId, LineDetector>();
  private readonly latestByLine = new Map<LineId, { at: number; signal: AnomalySignal | null }>();
  private readonly lastPush = new Map<LineId, { at: number; key: string }>();
  private readonly reputation: ReputationStore | null;
  private readonly model: AnomalyModel;
  private readonly now: () => number;
  private readonly logger: Pick<Console, "log" | "warn">;
  private lastPersist = 0;
  private loaded = false;

  constructor(private readonly deps: AnomalyServiceDeps) {
    this.model = deps.model ?? ANOMALY_MODEL;
    this.dwell = new DwellStats(this.model.k);
    this.reputation = deps.kv ? new ReputationStore(deps.kv) : null;
    this.now = deps.now ?? Date.now;
    this.logger = deps.logger ?? console;
  }

  /** Restore learned dwell statistics. Never throws. */
  async init(): Promise<void> {
    if (this.loaded || !this.deps.kv) return;
    this.loaded = true;
    try {
      this.dwell.load(await this.deps.kv.get(DWELL_KV_KEY));
    } catch (err) {
      this.logger.warn(`[anomaly] dwell stats not loaded: ${(err as Error)?.message ?? err}`);
    }
    this.lastPersist = this.now();
  }

  private detector(line: LineId): LineDetector {
    let d = this.detectors.get(line);
    if (!d) {
      d = new LineDetector({ line, stations: POSITION_STATIONS[line as PositionLineId] ?? [], loop: LOOP_LINES.has(line) }, this.dwell);
      this.detectors.set(line, d);
    }
    return d;
  }

  /** PositionService.onSnapshot. */
  async onSnapshots(snaps: readonly LineSnapshot[]): Promise<void> {
    let statuses: Map<LineId, LineStatus> | null = null;
    const officialStatus = async (): Promise<Map<LineId, LineStatus>> => {
      if (!statuses) {
        try {
          statuses = new Map((await this.deps.aggregator.getAll()).lines.map((s) => [s.line, s]));
        } catch {
          statuses = new Map();
        }
      }
      return statuses;
    };
    let crowd: Map<LineId, number> | null = null;
    const crowdLogOdds = async (line: LineId): Promise<number> => {
      crowd ??= await this.crowdByLine();
      return crowd.get(line) ?? 0;
    };

    for (const snap of snaps) {
      const det = this.detector(snap.line);
      // Learn only from normal operation: not while a signal is active or the official status is not normal.
      const active = this.latestByLine.get(snap.line)?.signal != null;
      const official = (await officialStatus()).get(snap.line);
      det.ingest(snap, { learn: !active && (official?.kind ?? "normal") === "normal" });

      const feats = det.features();
      const best = feats.reduce((a, b) => (sensorLogit(b, this.model) > sensorLogit(a, this.model) ? b : a));
      const z = sensorLogit(best, this.model);
      let signal: AnomalySignal | null = null;
      // Emit only when the official status is still normal; skip the lookups when even the strongest crowd
      // evidence could not lift P to the threshold.
      if (fuseProbability(z, CROWD_MAX) >= EMIT_P && official?.kind === "normal") {
        const c = await crowdLogOdds(snap.line);
        const p = fuseProbability(z, c);
        if (p >= EMIT_P) signal = this.buildSignal(snap.line, best, p, c);
      }
      this.latestByLine.set(snap.line, { at: snap.t, signal });
      if (signal) await this.maybePush(snap.line, signal, snap.t);
      else {
        const prev = this.lastPush.get(snap.line);
        if (prev) prev.key = ""; // the signal ended: the same one may push again after the cooldown
      }
    }
    await this.maybePersist();
  }

  /** GET /v1/anomalies/:line */
  latest(line: LineId): AnomalyResponse {
    const now = this.now();
    const e = this.latestByLine.get(line);
    if (!e || now - e.at > STALE_MS) return { line, generatedAt: new Date(now).toISOString(), signal: null };
    return { line, generatedAt: new Date(e.at).toISOString(), signal: e.signal };
  }

  private buildSignal(line: LineId, f: DirectionFeatures, p: number, crowd: number): AnomalySignal {
    const kind = signalKind(f);
    const evidence: string[] = [];
    let segment: AnomalySignal["segment"];
    let sinceMin: number;
    const stations = POSITION_STATIONS[line as PositionLineId] ?? [];
    if (kind === "stalled" && f.worstStall) {
      const s = f.worstStall;
      const pos = s.train.position;
      segment = { from: pos.fromStation, to: pos.toStation ?? pos.fromStation };
      sinceMin = Math.max(1, Math.round(s.elapsedSec / 60));
      const where = pos.toStation ? `between ${stationName(pos.fromStation)} and ${stationName(pos.toStation)}` : `at ${stationName(pos.fromStation)}`;
      const usual = Math.max(1, Math.round((s.medianSec ?? s.thresholdSec) / 60));
      evidence.push(`Train ${pos.trainNumber} has not moved ${where} for ${sinceMin} min (usually about ${usual} min).`);
      if (f.nStalled >= 2) evidence.push(`${f.nStalled} trains in this direction are standing longer than usual.`);
    } else {
      const g = f.worstGap!;
      const to = stations[g.station] ?? "";
      segment = { from: g.upstream.position.fromStation, to };
      sinceMin = Math.max(1, Math.round(g.sinceSec / 60));
      evidence.push(`No train has reached ${stationName(to)} for ${sinceMin} min (usual gap ${Math.max(1, Math.round(g.medianHeadwaySec / 60))} min).`);
      evidence.push(`The next train is at ${stationName(g.upstream.position.fromStation)}.`);
    }
    if (kind === "stalled" && f.worstGap && f.gap > 0) {
      evidence.push(`No train has reached ${stationName(stations[f.worstGap.station] ?? "")} for ${Math.max(1, Math.round(f.worstGap.sinceSec / 60))} min.`);
    }
    if (crowd >= 0.5) evidence.push("Riders report problems on this line (unconfirmed).");
    evidence.push("The official status still says normal service.");
    return { p: Math.round(p * 100) / 100, kind, segment, sinceMin, evidence, label: "unofficial" };
  }

  /** Reliability-weighted crowd log-odds per line (neutral prior, clamped), ai/crowd.ts. 0 without reports. */
  private async crowdByLine(): Promise<Map<LineId, number>> {
    const out = new Map<LineId, number>();
    if (!this.deps.reports) return out;
    try {
      const now = this.now();
      const [stored, rep] = await Promise.all([
        this.deps.reports.list({ from: new Date(now - MAX_AGE_MIN * 60_000), to: new Date(now + 1) }),
        this.reputation ? this.reputation.load(now) : Promise.resolve({ map: new Map() }),
      ]);
      const reports = stored.map(toFusionReport).filter((r): r is NonNullable<typeof r> => r !== null);
      for (const line of new Set(reports.map((r) => r.line))) {
        out.set(line, fuseCrowd({ line, kind: "normal" }, 0.5, reports, rep.map, new Date(now)).crowdLogOdds);
      }
    } catch (err) {
      this.logger.warn(`[anomaly] crowd reports unavailable: ${(err as Error)?.message ?? err}`);
    }
    return out;
  }

  private async maybePush(line: LineId, signal: AnomalySignal, t: number): Promise<void> {
    if (!this.deps.pushSignal) return;
    const key = `${signal.kind}|${signal.segment.from}|${signal.segment.to}`;
    const prev = this.lastPush.get(line);
    if (prev && (prev.key === key || t - prev.at < PUSH_COOLDOWN_MS)) return;
    this.lastPush.set(line, { at: t, key });
    try {
      await this.deps.pushSignal(line, { kind: signal.kind, p: signal.p });
    } catch (err) {
      this.logger.warn(`[anomaly] push failed: ${(err as Error)?.message ?? err}`);
    }
  }

  private async maybePersist(): Promise<void> {
    if (!this.deps.kv || this.now() - this.lastPersist < PERSIST_EVERY_MS) return;
    this.lastPersist = this.now();
    try {
      await this.deps.kv.put(DWELL_KV_KEY, this.dwell.toJSON());
    } catch (err) {
      this.logger.warn(`[anomaly] dwell stats not saved: ${(err as Error)?.message ?? err}`);
    }
  }
}
