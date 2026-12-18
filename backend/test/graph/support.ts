import type { LineObservation } from "../../src/history/types.js";
import type { Network } from "../../src/ml/graph/network.js";
import { HORIZONS_MIN, NUM_FEATURES, type GnnWeights } from "../../src/ml/graph/types.js";
import type { LineId } from "../../src/types.js";

/**
 * Hand-made weights that read the line's current delay only: logit_k = scale * f0_last + bias_k (f0 = delay / 60).
 * With the defaults, p_k ~ 1 exactly when the delay is above 10.5 / 11.5 / 13.5 min for +15 / +30 / +60, which on
 * `blockHistory` (delay = 10 + bins left in the block) means "the block is still on at the horizon": information
 * the gate's baseline does not have. Everything else is zero.
 */
export function persistenceWeights(net: Network, scale = 600, bias: number[] = [-105, -115, -135]): GnnWeights {
  const h1 = 8;
  const h2 = 8;
  const G = 16;
  const zeros = (r: number, c: number) => Array.from({ length: r }, () => new Array<number>(c).fill(0));
  const head = zeros(HORIZONS_MIN.length, 2 * G + 3);
  for (const row of head) row[2 * G] = scale;
  const b = bias.length === HORIZONS_MIN.length ? bias : HORIZONS_MIN.map(() => bias[0]!);
  return {
    schemaVersion: 1,
    networkHash: net.json.hash,
    arch: "stgnn-v1",
    numFeatures: NUM_FEATURES,
    hidden1: h1,
    hidden2: h2,
    gruHidden: G,
    windowSteps: 4,
    horizonsMin: [...HORIZONS_MIN],
    gc1: { w: zeros(h1, NUM_FEATURES), b: new Array(h1).fill(0) },
    gc2: { w: zeros(h2, h1), b: new Array(h2).fill(0) },
    gru: { wIh: zeros(3 * G, NUM_FEATURES + h2), wHh: zeros(3 * G, G), bIh: new Array(3 * G).fill(0), bHh: new Array(3 * G).fill(0) },
    head: { w: head, b },
    lineBias: zeros(net.lines.length, HORIZONS_MIN.length),
  };
}

/**
 * Delay blocks per line: 8 h (32 bins) out of every 40 h, phase-shifted per line. Inside a block the reported
 * delay is 10 + the bins left in the block (31 .. 0), so it says how long the delay lasts. 0 = not delayed.
 */
export function blockDelay(li: number, bin: number): number {
  const k = bin + li * 7;
  if (Math.floor(k / 32) % 5 !== 0) return 0;
  return 10 + (31 - (k % 32));
}

/** Line observations every 15 min for `bins` bins from `start` (heartbeats), following `blockDelay`. */
export function blockHistory(lines: readonly LineId[], start: number, bins: number): LineObservation[] {
  const rows: LineObservation[] = [];
  for (let b = 0; b < bins; b++) {
    const at = new Date(start + b * 15 * 60_000 + 60_000).toISOString();
    lines.forEach((line, li) => {
      const d = blockDelay(li, b);
      rows.push({ observedAt: at, line, kind: d ? "delayed" : "normal", delayMinutes: d || null, source: "test", message: null, fetchedAt: at, reason: "heartbeat" });
    });
  }
  return rows;
}
