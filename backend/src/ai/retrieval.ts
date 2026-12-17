import type { ShinkansenLineId as LineId } from "../types.js";
import type { CauseCategory } from "./cause.js";
import type { Incident } from "./incidents.js";

const STOP = new Set(
  "a an the and or of to in on at by for from with is are was were be been being due because this that these those it its as near some all trains train service line shinkansen up min minutes until".split(" "),
);
const CJK = /[぀-ヿ㐀-鿿豈-﫿]/;

/**
 * NFKC; Latin: lowercase word tokens minus stop words; CJK: character bigrams (no morphological analyzer);
 * digits dropped (numbers are not similarity signals).
 */
export function tokenize(text: string): string[] {
  const t = text.normalize("NFKC").toLowerCase();
  const out: string[] = [];
  let latin = "";
  let cjk = "";
  const flushLatin = () => {
    if (latin.length > 1 && !STOP.has(latin)) out.push(latin);
    latin = "";
  };
  const flushCjk = () => {
    if (cjk.length === 1) out.push(cjk);
    for (let i = 0; i + 1 < cjk.length; i++) out.push(cjk.slice(i, i + 2));
    cjk = "";
  };
  for (const ch of t) {
    if (/[a-z]/.test(ch)) {
      flushCjk();
      latin += ch;
    } else if (CJK.test(ch)) {
      flushLatin();
      cjk += ch;
    } else {
      flushLatin();
      flushCjk();
    }
  }
  flushLatin();
  flushCjk();
  return out;
}

export interface SearchHit {
  incident: Incident;
  score: number;
}

export interface SearchOptions {
  line?: LineId;
  cause?: CauseCategory;
  k?: number;
  /** Only incidents that started before this time. */
  before?: Date;
  /** Never return this incident (the query incident itself). */
  excludeId?: string;
  /** Skip incidents still open (no end) and seen at or after this time: the current disruption itself. */
  excludeOpenAfter?: Date;
}

export const BM25 = { k1: 1.2, b: 0.75 };
export const RRF_K = 60;

/**
 * Okapi BM25 over concatenated incident texts, fused with same-line, same-cause and recency rankings by
 * reciprocal rank fusion (k = 60). Recency only re-ranks candidates found by another ranking.
 */
export class IncidentIndex {
  private readonly docs: { tf: Map<string, number>; len: number }[];
  private readonly df = new Map<string, number>();
  private readonly avgLen: number;

  constructor(readonly incidents: readonly Incident[]) {
    this.docs = incidents.map((inc) => {
      const toks = tokenize(inc.texts.join("\n"));
      const tf = new Map<string, number>();
      for (const tok of toks) tf.set(tok, (tf.get(tok) ?? 0) + 1);
      for (const tok of tf.keys()) this.df.set(tok, (this.df.get(tok) ?? 0) + 1);
      return { tf, len: toks.length };
    });
    this.avgLen = this.docs.reduce((s, d) => s + d.len, 0) / Math.max(1, this.docs.length);
  }

  get size(): number {
    return this.incidents.length;
  }

  bm25(query: string): Float64Array {
    const q = [...new Set(tokenize(query))];
    const N = this.docs.length;
    const scores = new Float64Array(N);
    for (const tok of q) {
      const df = this.df.get(tok);
      if (!df) continue;
      const idf = Math.log(1 + (N - df + 0.5) / (df + 0.5));
      this.docs.forEach((d, i) => {
        const f = d.tf.get(tok);
        if (!f) return;
        scores[i]! += (idf * f * (BM25.k1 + 1)) / (f + BM25.k1 * (1 - BM25.b + (BM25.b * d.len) / (this.avgLen || 1)));
      });
    }
    return scores;
  }

  search(query: string, opts: SearchOptions = {}): SearchHit[] {
    const k = opts.k ?? 5;
    const before = opts.before?.getTime() ?? Infinity;
    const bm = this.bm25(query);
    const openAfter = opts.excludeOpenAfter?.getTime() ?? Infinity;
    const eligible = this.incidents
      .map((_, i) => i)
      .filter((i) => {
        const inc = this.incidents[i]!;
        if (Date.parse(inc.start) >= before || inc.id === opts.excludeId) return false;
        return !(inc.end === null && Date.parse(inc.lastSeen) >= openAfter);
      });
    const byBm = (a: number, b: number) => bm[b]! - bm[a]! || Date.parse(this.incidents[b]!.start) - Date.parse(this.incidents[a]!.start);
    const lists: number[][] = [];
    lists.push(eligible.filter((i) => bm[i]! > 0).sort(byBm));
    if (opts.line) lists.push(eligible.filter((i) => this.incidents[i]!.line === opts.line).sort(byBm));
    if (opts.cause && opts.cause !== "other") lists.push(eligible.filter((i) => this.incidents[i]!.cause === opts.cause).sort(byBm));
    const candidates = new Set(lists.flat());
    lists.push([...candidates].sort((a, b) => Date.parse(this.incidents[b]!.start) - Date.parse(this.incidents[a]!.start)));
    const fused = new Map<number, number>();
    for (const list of lists) list.forEach((i, rank) => fused.set(i, (fused.get(i) ?? 0) + 1 / (RRF_K + rank + 1)));
    return [...fused.entries()]
      .sort((a, b) => b[1] - a[1])
      .slice(0, k)
      .map(([i, score]) => ({ incident: this.incidents[i]!, score: Math.round(score * 1e5) / 1e5 }));
  }
}
