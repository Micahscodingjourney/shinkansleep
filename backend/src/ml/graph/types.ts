import type { LineId } from "../../types.js";

/**
 * Delay propagation across the Tokyo network (docs/WAVE3.md section 2, docs/AI.md section 14).
 *
 * Shared contract between the TypeScript server (`infer.ts`, `features.ts`, `gate.ts`) and the offline
 * PyTorch trainer (`forecast/shinkansleep_forecast/graph/`). Change both together; the parity test
 * (`test/graph/parity.test.ts`, fixture written by PyTorch) fails when they drift.
 */

export const NETWORK_VERSION = 1;
export const EDGE_KINDS = ["line", "transfer", "walk", "through"] as const;
export type EdgeKind = (typeof EDGE_KINDS)[number];
/** Edge weights of the graph convolution's adjacency (and stored in network.json for the trainer). */
export const EDGE_WEIGHTS: Record<EdgeKind, number> = { line: 1, transfer: 0.5, walk: 0.25, through: 1 };

export interface NetworkJson {
  version: number;
  source: string;
  generator: string;
  /** sha256 prefix over {lines, nodes, edges}; weights carry it and only run on the same graph. */
  hash: string;
  edgeKinds: string[];
  edgeWeights: number[];
  /** All line ids, the order of the model's per-line outputs (= LINES in src/types.ts). */
  lines: string[];
  /** "line:station" ids (station = iOS StationCatalog id). */
  nodes: string[];
  /** Directed [from, to, kindIndex]; every edge is stored in both directions. */
  edges: [number, number, number][];
}

/** Time step of the network state (minutes): the admin history export's bins. */
export const STEP_MIN = 15;
/** Steps of history the GRU reads (t - 45 min .. t). */
export const WINDOW_STEPS = 4;
/** Prediction horizons (minutes after the start of the current bin). */
export const HORIZONS_MIN = [15, 30, 60] as const;
export type HorizonMin = (typeof HORIZONS_MIN)[number];
/** Target: the line shows a delay of at least this many minutes (or is suspended) at the horizon. */
export const TARGET_DELAY_MIN = 10;

/**
 * Node features per step (F = 6), all in [0, 1]:
 *  0 line delay: min(maxDelayMin, 60) / 60 of the node's line in the bin (0 when unknown);
 *  1 line suspended (1/0);
 *  2 line state unknown in the bin (recorder down / unknown status) (1/0);
 *  3 node delay: min(max train delay at this station in the bin, 30) / 30 from train positions (0 when none);
 *  4 positions available for the node's line in the bin (1/0);
 *  5 line delayed now: 10+ min or suspended (1/0), the target's own definition.
 */
export const NUM_FEATURES = 6;
/** Features of the line's own current state the head reads directly ([0, 1, 2, 5]). */
export const HEAD_LINE_FEATURES = [0, 1, 2, 5] as const;

/** Plain-JSON weights exported by the trainer (`POST /v1/admin/graph-weights`). Matrices are row-major [out][in]. */
export interface GnnWeights {
  schemaVersion: 1;
  /** Must equal network.json's hash. */
  networkHash: string;
  /** e.g. "stgnn-v1". */
  arch: "stgnn-v1";
  numFeatures: number;
  hidden1: number;
  hidden2: number;
  gruHidden: number;
  windowSteps: number;
  horizonsMin: number[];
  /** Graph conv 1: W [hidden1][F], b [hidden1]. */
  gc1: { w: number[][]; b: number[] };
  gc2: { w: number[][]; b: number[] };
  /** torch.nn.GRUCell layout: rows [r; z; n] (3 * gruHidden), input = [x_t ; gc2 output]. */
  gru: { wIh: number[][]; wHh: number[][]; bIh: number[]; bHh: number[] };
  /** Head over [mean_h ; max_h ; last-step line features HEAD_LINE_FEATURES (4)] -> one logit per horizon. */
  head: { w: number[][]; b: number[] };
  /** Per-line logit offset [lines][horizons] (network.json's line order), applied while the line is not delayed now. */
  lineBias: number[][];
}

/** Brier and log loss per horizon (backtest). */
export interface HorizonScore {
  horizonMin: number;
  n: number;
  events: number;
  brierModel: number;
  brierBaseline: number;
  brierDiffusion: number;
  logLossModel: number;
  logLossBaseline: number;
}

export interface GraphGate {
  evaluatedAt: string;
  /** Out-of-sample window: [from, to). */
  from: string;
  to: string;
  origins: number;
  horizons: HorizonScore[];
  useModel: boolean;
  reason: string;
}

/** Upload body (`POST /v1/admin/graph-weights`). */
export interface GraphUpload {
  schemaVersion: 1;
  model: string;
  createdAt: string;
  /** Training data ends here; the server's backtest scores only origins at or after it. */
  trainedThrough: string;
  weights: GnnWeights;
  /** The trainer's own held-out scores (informational; the server's gate decides). */
  jobBacktest?: unknown;
}

/** What the server stores in KV (`ml:graph:v1`). */
export interface StoredGraphModel {
  schemaVersion: 1;
  model: string;
  modelVersion: string;
  createdAt: string;
  receivedAt: string;
  trainedThrough: string;
  weights: GnnWeights;
  gate: GraphGate;
  jobBacktest: unknown;
}

/** GET /v1/propagation?line= (docs/API.md). */
export interface PropagationResponse {
  line: LineId;
  generatedAt: string;
  source: "gnn" | "diffusion";
  horizons: { min: HorizonMin; p: number }[];
  /** Delayed or suspended lines whose delay can reach `line`, strongest first; `via` = the transfer station on `line`. */
  upstream: { line: LineId; delayMin: number | null; via: string }[];
  modelVersion: string;
}

/** One line's state in one 15-minute bin (the export's `maxDelayMin`, `kind`). */
export interface LineBin {
  maxDelayMin: number;
  kind: "normal" | "notice" | "delayed" | "suspended";
}
