import type { LineId } from "../../types.js";
import { NETWORK_DATA } from "./networkData.js";
import type { EdgeKind, NetworkJson } from "./types.js";

/**
 * The network graph in the shapes inference needs: node -> line index, per-line node lists, and the
 * symmetric normalized adjacency with self loops (Kipf & Welling 2017, "Semi-supervised classification with
 * graph convolutional networks", ICLR): A_hat = D^-1/2 (A + I) D^-1/2 with A's entries the edge-kind weights.
 * The PyTorch trainer builds exactly the same matrix from network.json (graph/network.py).
 */
export class Network {
  readonly json: NetworkJson;
  readonly lines: LineId[];
  readonly lineIndex: Map<LineId, number>;
  /** Line index of each node. */
  readonly nodeLine: Int32Array;
  /** Station id of each node. */
  readonly nodeStation: string[];
  /** Node indices per line (line order). */
  readonly lineNodes: number[][];
  readonly nodeIndex: Map<string, number>;
  /** CSR normalized adjacency incl. self loops: row i has entries rowPtr[i]..rowPtr[i+1]. */
  readonly rowPtr: Int32Array;
  readonly colIdx: Int32Array;
  readonly val: Float64Array;
  /** Strongest coupling between two lines (diffusion), with the station on the target line where it happens. */
  readonly lineLinks: Map<number, { to: number; kind: EdgeKind; via: string }[]>;

  constructor(json: NetworkJson) {
    this.json = json;
    this.lines = json.lines as LineId[];
    this.lineIndex = new Map(this.lines.map((l, i) => [l, i]));
    const n = json.nodes.length;
    this.nodeLine = new Int32Array(n);
    this.nodeStation = [];
    this.nodeIndex = new Map();
    this.lineNodes = this.lines.map(() => []);
    json.nodes.forEach((id, i) => {
      const sep = id.indexOf(":");
      const li = this.lineIndex.get(id.slice(0, sep) as LineId);
      if (li === undefined) throw new Error(`node ${id}: unknown line`);
      this.nodeLine[i] = li;
      this.nodeStation.push(id.slice(sep + 1));
      this.nodeIndex.set(id, i);
      this.lineNodes[li]!.push(i);
    });
    // Degrees (self loop weight 1).
    const deg = new Float64Array(n).fill(1);
    for (const [a, , k] of json.edges) deg[a]! += json.edgeWeights[k]!;
    const rows: { c: number; v: number }[][] = Array.from({ length: n }, (_, i) => [{ c: i, v: 1 / deg[i]! }]);
    for (const [a, b, k] of json.edges) rows[a]!.push({ c: b, v: json.edgeWeights[k]! / Math.sqrt(deg[a]! * deg[b]!) });
    this.rowPtr = new Int32Array(n + 1);
    let nnz = 0;
    for (let i = 0; i < n; i++) {
      rows[i]!.sort((x, y) => x.c - y.c);
      nnz += rows[i]!.length;
      this.rowPtr[i + 1] = nnz;
    }
    this.colIdx = new Int32Array(nnz);
    this.val = new Float64Array(nnz);
    let p = 0;
    for (const r of rows) for (const e of r) {
      this.colIdx[p] = e.c;
      this.val[p++] = e.v;
    }
    // Line-level links for the diffusion baseline and the `upstream` list.
    const strength: Record<EdgeKind, number> = { through: 3, transfer: 2, walk: 1, line: 0 };
    const best = new Map<string, { kind: EdgeKind; via: string }>();
    for (const [a, b, k] of json.edges) {
      const la = this.nodeLine[a]!;
      const lb = this.nodeLine[b]!;
      if (la === lb) continue;
      const kind = json.edgeKinds[k] as EdgeKind;
      const key = `${la}|${lb}`;
      const prev = best.get(key);
      // Prefer the stronger kind; among equals, the lexicographically first station (deterministic).
      if (!prev || strength[kind] > strength[prev.kind] || (strength[kind] === strength[prev.kind] && this.nodeStation[b]! < prev.via)) {
        best.set(key, { kind, via: this.nodeStation[b]! });
      }
    }
    this.lineLinks = new Map();
    for (const [key, v] of best) {
      const [la, lb] = key.split("|").map(Number) as [number, number];
      const list = this.lineLinks.get(la) ?? [];
      list.push({ to: lb, ...v });
      this.lineLinks.set(la, list);
    }
  }

  get numNodes(): number {
    return this.nodeLine.length;
  }

  /** y = A_hat x for x of shape [nodes][dim] stored row-major in a Float64Array. */
  propagate(x: Float64Array, dim: number): Float64Array {
    const n = this.numNodes;
    const y = new Float64Array(n * dim);
    for (let i = 0; i < n; i++) {
      const yo = i * dim;
      for (let p = this.rowPtr[i]!; p < this.rowPtr[i + 1]!; p++) {
        const v = this.val[p]!;
        const xo = this.colIdx[p]! * dim;
        for (let d = 0; d < dim; d++) y[yo + d]! += v * x[xo + d]!;
      }
    }
    return y;
  }
}

let shared: Network | null = null;
/** The checked-in network (networkData.ts, generated together with network.json). */
export function network(): Network {
  return (shared ??= new Network(NETWORK_DATA));
}
