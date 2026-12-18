import type { KeyValueStore } from "../../history/kv.js";
import type { LineId, LineStatus } from "../../types.js";
import { intervalOfRow } from "../distribution.js";
import { DAY_MS, MIN_MS } from "../time.js";
import { diffuse, type LineNow } from "./diffusion.js";
import { STEP_MS, StateGrid } from "./features.js";
import { evaluateGraphGate } from "./gate.js";
import { type GraphHistory, gridFromHistory } from "./history.js";
import { checkWeights, infer } from "./infer.js";
import { type Network, network } from "./network.js";
import {
  type GnnWeights,
  type GraphGate,
  type GraphUpload,
  HORIZONS_MIN,
  type HorizonMin,
  type PropagationResponse,
  type StoredGraphModel,
  WINDOW_STEPS,
} from "./types.js";

export const GRAPH_KV_KEY = "ml:graph:v1";
export const GRAPH_UPLOAD_PATH = "/v1/admin/graph-weights";
export const DIFFUSION_VERSION = "diffusion-v1";
/** Served answers are reused this long (one forward pass covers every line). */
export const PROPAGATION_TTL_MS = 60_000;
/** A status older than this is treated as unknown (docs/ARCHITECTURE.md: stale after 10 min). */
const STALE_MS = 10 * MIN_MS;
/** Base rate of a 10+ min delay when no empirical prior is wired. */
const DEFAULT_PRIOR = 0.02;
/** The gate reads this much history before `trainedThrough` (to fit the baseline) and at most this much after. */
const GATE_PRIOR_DAYS = 28;
const GATE_EVAL_MAX_DAYS = 14;

export interface PropagationDeps {
  kv: KeyValueStore | null;
  history: GraphHistory | null;
  /** Current official statuses (the aggregator's snapshot). */
  statuses: () => Promise<LineStatus[]>;
  /** P(delay >= 10 min) of `line` at `at` (the empirical prior); default 0.02. */
  prior?: (line: LineId, at: Date) => number;
  now: () => Date;
  logger?: Pick<Console, "log" | "warn">;
  /** Override the network (tests). */
  net?: Network;
}

export type GraphIngestResult =
  | { ok: true; summary: GraphModelSummary }
  | { ok: false; status: 400 | 409 | 503; error: string; issues?: string[] };

export type GraphModelSummary = Omit<StoredGraphModel, "weights"> & { served: boolean; parameters: number };

interface Snapshot {
  at: number;
  source: "gnn" | "diffusion";
  modelVersion: string;
  p: number[][];
  upstream: PropagationResponse["upstream"][];
}

const r2 = (v: number) => Math.round(v * 100) / 100;

export function countParameters(w: GnnWeights): number {
  const m = (x: number[][]) => x.reduce((s, r) => s + r.length, 0);
  return m(w.gc1.w) + w.gc1.b.length + m(w.gc2.w) + w.gc2.b.length + m(w.gru.wIh) + m(w.gru.wHh) + w.gru.bIh.length + w.gru.bHh.length + m(w.head.w) + w.head.b.length + m(w.lineBias);
}

/** Line state for the model and the diffusion from an official status (stale or unknown -> unknown). */
export function lineNow(s: LineStatus | undefined, now: number): LineNow {
  if (!s) return { kind: "unknown", delayMinutes: null };
  const at = Date.parse(s.fetchedAt);
  if (!Number.isFinite(at) || now - at > STALE_MS) return { kind: "unknown", delayMinutes: null };
  return { kind: s.kind, delayMinutes: s.delayMinutes };
}

/**
 * GET /v1/propagation: P(line L shows a 10+ min delay in 15 / 30 / 60 min | network state now), from the GNN
 * when an uploaded model passed the backtest gate, else from the diffusion baseline. Informational only: the app
 * never moves an alarm on it (docs/AI.md section 1).
 */
export class PropagationService {
  private model: StoredGraphModel | null = null;
  private cache: Snapshot | null = null;
  private inflight: Promise<Snapshot> | null = null;
  private ingesting = false;
  readonly net: Network;

  constructor(private readonly deps: PropagationDeps) {
    this.net = deps.net ?? network();
  }

  async init(): Promise<void> {
    if (!this.deps.kv) return;
    try {
      const s = await this.deps.kv.get<StoredGraphModel>(GRAPH_KV_KEY);
      if (s && s.schemaVersion === 1 && s.weights && s.gate) this.model = s;
    } catch (err) {
      this.deps.logger?.warn(`[graph] cannot load the GNN weights: ${(err as Error)?.message ?? err}`);
    }
  }

  /** Is the GNN what /v1/propagation serves? */
  served(): boolean {
    const m = this.model;
    return !!m && m.gate.useModel && m.weights.networkHash === this.net.json.hash && checkWeights(m.weights, this.net).length === 0;
  }

  summary(): GraphModelSummary | null {
    if (!this.model) return null;
    const { weights, ...rest } = this.model;
    return { ...rest, served: this.served(), parameters: countParameters(weights) };
  }

  /** Validate, backtest on the server's history (gate), store, swap in. */
  async ingest(body: unknown): Promise<GraphIngestResult> {
    if (this.ingesting) return { ok: false, status: 409, error: "ingest_in_progress" };
    this.ingesting = true;
    try {
      const now = this.deps.now();
      const u = body as Partial<GraphUpload> | null;
      const issues: string[] = [];
      if (!u || typeof u !== "object") return { ok: false, status: 400, error: "invalid_upload", issues: ["body must be an object"] };
      if (u.schemaVersion !== 1) issues.push("schemaVersion must be 1");
      if (typeof u.model !== "string" || !/^[\w.-]{1,64}$/.test(u.model)) issues.push("model must be a short id");
      const created = Date.parse(String(u.createdAt));
      const trained = Date.parse(String(u.trainedThrough));
      if (!Number.isFinite(created)) issues.push("createdAt must be an ISO time");
      if (!Number.isFinite(trained) || trained > now.getTime() + MIN_MS) issues.push("trainedThrough must be an ISO time, not in the future");
      if (!u.weights || typeof u.weights !== "object") issues.push("weights missing");
      else issues.push(...checkWeights(u.weights, this.net));
      if (issues.length) return { ok: false, status: 400, error: "invalid_upload", issues };
      const gate = await this.runGate(u.weights!, trained, now);
      const stored: StoredGraphModel = {
        schemaVersion: 1,
        model: u.model!,
        modelVersion: `${u.model}-${new Date(created).toISOString().slice(0, 10)}`,
        createdAt: new Date(created).toISOString(),
        receivedAt: now.toISOString(),
        trainedThrough: new Date(trained).toISOString(),
        weights: u.weights!,
        gate,
        jobBacktest: u.jobBacktest ?? null,
      };
      if (this.deps.kv) {
        try {
          await this.deps.kv.put(GRAPH_KV_KEY, stored);
        } catch (err) {
          return { ok: false, status: 503, error: "store_failed", issues: [(err as Error)?.message ?? String(err)] };
        }
      }
      this.model = stored;
      this.cache = null;
      this.deps.logger?.log(`[graph] GNN ${stored.modelVersion}: ${gate.useModel ? "served" : "not served"} (${gate.reason})`);
      return { ok: true, summary: this.summary()! };
    } finally {
      this.ingesting = false;
    }
  }

  private async runGate(weights: GnnWeights, trainedThrough: number, now: Date): Promise<GraphGate> {
    const end = Math.min(now.getTime(), trainedThrough + GATE_EVAL_MAX_DAYS * DAY_MS);
    const from = trainedThrough - GATE_PRIOR_DAYS * DAY_MS;
    if (!this.deps.history) {
      return { evaluatedAt: now.toISOString(), from: new Date(trainedThrough).toISOString(), to: new Date(end).toISOString(), origins: 0, horizons: [], useModel: false, reason: "no history store to backtest on" };
    }
    // Positions only matter for the scored (window) bins; the baseline is fitted on line states alone.
    const grid = await gridFromHistory(this.net, this.deps.history, from, end, { positionsFrom: trainedThrough - DAY_MS });
    const startBin = Math.ceil((trainedThrough - grid.t0) / STEP_MS);
    return evaluateGraphGate(grid, weights, startBin, now);
  }

  /** Answer for one line (cached snapshot of all lines). */
  async get(line: LineId): Promise<PropagationResponse> {
    const snap = await this.snapshot();
    const li = this.net.lineIndex.get(line)!;
    return {
      line,
      generatedAt: new Date(snap.at).toISOString(),
      source: snap.source,
      horizons: HORIZONS_MIN.map((min, k) => ({ min: min as HorizonMin, p: r2(snap.p[li]![k]!) })),
      upstream: snap.upstream[li]!,
      modelVersion: snap.modelVersion,
    };
  }

  private snapshot(): Promise<Snapshot> {
    const now = this.deps.now().getTime();
    if (this.cache && now - this.cache.at < PROPAGATION_TTL_MS) return Promise.resolve(this.cache);
    if (!this.inflight) {
      this.inflight = this.compute(now)
        .then((s) => (this.cache = s))
        .finally(() => {
          this.inflight = null;
        });
    }
    return this.inflight;
  }

  private async compute(now: number): Promise<Snapshot> {
    const statuses = await this.deps.statuses();
    const byLine = new Map(statuses.map((s) => [s.line, s]));
    const states = new Map<LineId, LineNow>(this.net.lines.map((l) => [l, lineNow(byLine.get(l), now)]));
    const priorFn = this.deps.prior;
    const prior = (li: number, h: number) => {
      if (!priorFn) return DEFAULT_PRIOR;
      try {
        const p = priorFn(this.net.lines[li]!, new Date(now + h * MIN_MS));
        return Number.isFinite(p) ? p : DEFAULT_PRIOR;
      } catch {
        return DEFAULT_PRIOR;
      }
    };
    const d = diffuse(this.net, states, prior);
    const upstream = d.upstream.map((list) => list.map(({ line, delayMin, via }) => ({ line, delayMin, via })));
    if (this.served()) {
      try {
        const grid = await this.liveGrid(now, states, byLine);
        const p = infer(this.net, this.model!.weights, grid.features(WINDOW_STEPS - 1));
        if (p.every((row) => row.every((v) => Number.isFinite(v)))) return { at: now, source: "gnn", modelVersion: this.model!.modelVersion, p, upstream };
      } catch (err) {
        this.deps.logger?.warn(`[graph] GNN inference failed, serving the diffusion: ${(err as Error)?.message ?? err}`);
      }
    }
    return { at: now, source: "diffusion", modelVersion: DIFFUSION_VERSION, p: d.p, upstream };
  }

  /** The last WINDOW_STEPS bins from history, with the current bin overwritten by the live statuses. */
  private async liveGrid(now: number, states: Map<LineId, LineNow>, byLine: Map<LineId, LineStatus>): Promise<StateGrid> {
    const cur = Math.floor(now / STEP_MS) * STEP_MS;
    const from = cur - (WINDOW_STEPS - 1) * STEP_MS;
    const grid = this.deps.history ? await gridFromHistory(this.net, this.deps.history, from, now + 1) : new StateGrid(this.net, from, WINDOW_STEPS);
    for (const line of this.net.lines) {
      const s = states.get(line)!;
      if (s.kind === "unknown") continue;
      const iv = intervalOfRow(line, { kind: s.kind, delayMinutes: s.delayMinutes, source: byLine.get(line)?.source ?? "none" });
      if (iv) grid.setLine(line, cur, Math.min(iv.lo, 24 * 60), s.kind);
    }
    return grid;
  }
}
