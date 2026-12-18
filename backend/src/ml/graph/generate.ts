import { createHash } from "node:crypto";
import { readFileSync, writeFileSync } from "node:fs";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { LINES, type LineId } from "../../types.js";
import { EDGE_KINDS, EDGE_WEIGHTS, type EdgeKind, NETWORK_VERSION, type NetworkJson } from "./types.js";

/**
 * Generator of the static Tokyo rail network graph (docs/WAVE3.md section 2):
 *
 *   cd backend && npx tsx src/ml/graph/generate.ts           # rewrites network.json + networkData.ts
 *   cd backend && npx tsx src/ml/graph/generate.ts --check   # exits 1 when the checked-in files are stale
 *
 * Nodes are (line, station) pairs: every station on a line's own track in the iOS `StationCatalog`
 * (`ownTrackSequences`, the same ids as `/v1/positions` stations). Edges, stored in both directions:
 *  - `line`: consecutive stations along a line (and the Yamanote loop's closing pair);
 *  - `transfer`: the same station id on two lines (an in-station transfer);
 *  - `walk`: different ids of one transfer complex (Ōtemachi ↔ Tōkyō, Daimon ↔ Hamamatsuchō, ...) below;
 *  - `through`: through-running pairs at their junction (Fukutoshin ↔ Tōyoko at Shibuya, ...) below. A through
 *    pair replaces the plain transfer edge between the same two nodes.
 * `test/graph/network.test.ts` regenerates the graph from the Swift file and fails when it drifts.
 */

/** Different catalog ids that form one transfer complex (walking transfer, often a separate fare gate). */
export const WALK_TRANSFERS: readonly (readonly [string, string])[] = [
  ["otemachi", "tokyo"],
  ["nijubashimae", "tokyo"],
  ["kyobashi", "tokyo"],
  ["daimon", "hamamatsucho"],
  ["shiodome", "shimbashi"],
  ["hibiya", "yurakucho"],
  ["ginza-itchome", "ginza"],
  ["uchisaiwaicho", "shimbashi"],
  ["ueno-okachimachi", "okachimachi"],
  ["ueno-okachimachi", "ueno-hirokoji"],
  ["naka-okachimachi", "okachimachi"],
  ["shin-ochanomizu", "ochanomizu"],
  ["awajicho", "ogawamachi"],
  ["shin-ochanomizu", "ogawamachi"],
  ["kokkai-gijidomae", "tameike-sanno"],
  ["akasaka-mitsuke", "nagatacho"],
  ["meiji-jingumae", "harajuku"],
  ["shinjuku-nishiguchi", "shinjuku"],
  ["tochomae", "shinjuku-nishiguchi"],
  ["bakurocho", "bakuro-yokoyama"],
  ["higashi-nihombashi", "bakuro-yokoyama"],
  ["mitsukoshimae", "shin-nihombashi"],
  ["sengakuji", "takanawa-gateway"],
  ["kasuga", "korakuen"],
  ["keikyu-kawasaki", "kawasaki"],
  ["keikyu-kamata", "kamata"],
  ["kitashinagawa", "shinagawa"],
  ["kotake-mukaihara", "wakoshi"],
  ["hamacho", "ningyocho"],
  ["yoyogi", "sendagaya"],
  ["kokuritsu-kyogijo", "sendagaya"],
  ["mizonokuchi", "musashi-mizonokuchi"],
  ["minami-senju", "kita-senju"],
  ["nishi-nippori", "nippori"],
];

/**
 * Through-running pairs `[lineA, lineB, junction station]`: trains of one line continue onto the other, so a
 * delay crosses at once (Wave 3 spec: Fukutoshin↔Tōyoko, Hanzōmon↔Den-en-toshi, Asakusa↔Keikyū, Mita↔Meguro,
 * Shōnan-Shinjuku / Ueno-Tōkyō links), plus the Shinkansen's own through services.
 */
export const THROUGH_RUNNING: readonly (readonly [LineId, LineId, string])[] = [
  ["metroFukutoshin", "tokyuToyoko", "shibuya"],
  ["metroHanzomon", "tokyuDenEnToshi", "shibuya"],
  ["toeiAsakusa", "keikyuMain", "sengakuji"],
  ["toeiMita", "tokyuMeguro", "meguro"],
  ["metroNamboku", "tokyuMeguro", "meguro"],
  ["tokyuToyoko", "minatomirai", "yokohama"],
  ["metroChiyoda", "jobanLocal", "ayase"],
  ["metroTozai", "chuoSobuLocal", "nakano"],
  ["metroTozai", "chuoSobuLocal", "nishi-funabashi"],
  ["metroYurakucho", "metroFukutoshin", "kotake-mukaihara"],
  ["shonanShinjuku", "utsunomiya", "omiya"],
  ["shonanShinjuku", "takasaki", "omiya"],
  ["shonanShinjuku", "yokosuka", "nishi-oi"],
  ["shonanShinjuku", "tokaidoLine", "ofuna"],
  ["uenoTokyo", "utsunomiya", "ueno"],
  ["uenoTokyo", "takasaki", "ueno"],
  ["uenoTokyo", "tokaidoLine", "tokyo"],
  ["uenoTokyo", "jobanRapid", "tokyo"],
  ["yokosuka", "sobuRapid", "tokyo"],
  ["tokaido", "sanyo", "shin-osaka"],
  ["sanyo", "kyushu", "hakata"],
  ["tohoku", "yamagata", "fukushima"],
  ["tohoku", "akita", "morioka"],
  ["tohoku", "hokkaido", "shin-aomori"],
  ["tohoku", "joetsu", "omiya"],
  ["joetsu", "hokuriku", "takasaki"],
];

/** Loop lines: the last station connects back to the first. */
export const LOOPS: readonly LineId[] = ["yamanote"];

/** `ownTrackSequences` of StationCatalog.swift, per line. */
export function parseOwnTrack(swift: string): Map<LineId, string[]> {
  const start = swift.indexOf("ownTrackSequences: [ShinkansenLine: [String]] = [");
  if (start < 0) throw new Error("ownTrackSequences not found in StationCatalog.swift");
  const end = swift.indexOf("throughPrefixes", start);
  const body = swift.slice(start, end < 0 ? undefined : end);
  const out = new Map<LineId, string[]>();
  for (const line of LINES) {
    const m = new RegExp(`\\.${line}:\\s*\\[([^\\]]*)\\]`).exec(body);
    if (!m) throw new Error(`no station sequence for ${line}`);
    out.set(line, [...m[1]!.matchAll(/"([^"]+)"/g)].map((x) => x[1]!));
  }
  return out;
}

/** sha256 over the structure (lines, nodes, edges): weights trained on one graph refuse to run on another. */
export function networkHash(n: Pick<NetworkJson, "lines" | "nodes" | "edges">): string {
  return createHash("sha256").update(JSON.stringify({ lines: n.lines, nodes: n.nodes, edges: n.edges })).digest("hex").slice(0, 16);
}

export function buildNetwork(swift: string): NetworkJson {
  const seqs = parseOwnTrack(swift);
  const nodes: string[] = [];
  const index = new Map<string, number>();
  const byStation = new Map<string, number[]>();
  for (const line of LINES) {
    for (const station of seqs.get(line)!) {
      const id = `${line}:${station}`;
      if (index.has(id)) continue; // a station listed twice on one line (none today)
      index.set(id, nodes.length);
      nodes.push(id);
      const list = byStation.get(station) ?? [];
      list.push(index.get(id)!);
      byStation.set(station, list);
    }
  }
  // Undirected edge set keyed "i|j" (i < j) -> kind; a stronger kind wins.
  const rank: Record<EdgeKind, number> = { walk: 0, transfer: 1, line: 2, through: 3 };
  const und = new Map<string, EdgeKind>();
  const add = (a: number, b: number, kind: EdgeKind) => {
    if (a === b) return;
    const key = a < b ? `${a}|${b}` : `${b}|${a}`;
    const prev = und.get(key);
    if (!prev || rank[kind] > rank[prev]) und.set(key, kind);
  };
  for (const line of LINES) {
    const st = seqs.get(line)!;
    for (let k = 0; k + 1 < st.length; k++) add(index.get(`${line}:${st[k]}`)!, index.get(`${line}:${st[k + 1]}`)!, "line");
    if (LOOPS.includes(line) && st.length > 2) add(index.get(`${line}:${st[st.length - 1]}`)!, index.get(`${line}:${st[0]}`)!, "line");
  }
  for (const list of byStation.values()) for (const a of list) for (const b of list) if (a < b) add(a, b, "transfer");
  for (const [s1, s2] of WALK_TRANSFERS) {
    const a = byStation.get(s1);
    const b = byStation.get(s2);
    if (!a || !b) throw new Error(`walk transfer ${s1} <-> ${s2}: station not in the catalog`);
    for (const i of a) for (const j of b) add(i, j, "walk");
  }
  for (const [l1, l2, station] of THROUGH_RUNNING) {
    const a = index.get(`${l1}:${station}`);
    const b = index.get(`${l2}:${station}`);
    if (a === undefined || b === undefined) throw new Error(`through-running ${l1} <-> ${l2} at ${station}: node missing`);
    add(a, b, "through");
  }
  const edges: [number, number, number][] = [];
  const keys = [...und.keys()].map((k) => k.split("|").map(Number) as [number, number]).sort((x, y) => x[0] - y[0] || x[1] - y[1]);
  for (const [a, b] of keys) {
    const kind = EDGE_KINDS.indexOf(und.get(`${a}|${b}`)!);
    edges.push([a, b, kind], [b, a, kind]);
  }
  edges.sort((x, y) => x[0] - y[0] || x[1] - y[1]);
  const lines = [...LINES];
  const base = { lines, nodes, edges };
  return {
    version: NETWORK_VERSION,
    source: "ios/Shinkansleep/Core/StationCatalog.swift (ownTrackSequences)",
    generator: "backend/src/ml/graph/generate.ts",
    hash: networkHash(base),
    edgeKinds: [...EDGE_KINDS],
    edgeWeights: EDGE_KINDS.map((k) => EDGE_WEIGHTS[k]),
    ...base,
  };
}

/** Compact, diff-friendly JSON: one node or edge per line. */
export function formatNetwork(n: NetworkJson): string {
  const head = { version: n.version, source: n.source, generator: n.generator, hash: n.hash, edgeKinds: n.edgeKinds, edgeWeights: n.edgeWeights, lines: n.lines };
  const headJson = JSON.stringify(head, null, 2);
  const nodes = n.nodes.map((x) => `    ${JSON.stringify(x)}`).join(",\n");
  const edges = n.edges.map((e) => `    ${JSON.stringify(e)}`).join(",\n");
  return `${headJson.slice(0, -2)},\n  "nodes": [\n${nodes}\n  ],\n  "edges": [\n${edges}\n  ]\n}\n`;
}

/** The TypeScript copy served at runtime (`tsc` does not copy JSON into dist/). */
export function formatNetworkModule(n: NetworkJson): string {
  return [
    "// Generated by backend/src/ml/graph/generate.ts from network.json's source. Do not edit by hand.",
    'import type { NetworkJson } from "./types.js";',
    "",
    `export const NETWORK_DATA: NetworkJson = ${JSON.stringify(n)};`,
    "",
  ].join("\n");
}

const here = dirname(fileURLToPath(import.meta.url));
export const SWIFT_CATALOG = resolve(here, "../../../../ios/Shinkansleep/Core/StationCatalog.swift");
export const NETWORK_JSON_PATH = join(here, "network.json");
export const NETWORK_MODULE_PATH = join(here, "networkData.ts");

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const net = buildNetwork(readFileSync(SWIFT_CATALOG, "utf8"));
  const json = formatNetwork(net);
  const mod = formatNetworkModule(net);
  if (process.argv.includes("--check")) {
    const stale = readFileSync(NETWORK_JSON_PATH, "utf8") !== json || readFileSync(NETWORK_MODULE_PATH, "utf8") !== mod;
    console.log(stale ? "network.json is stale: run npx tsx src/ml/graph/generate.ts" : "network.json is up to date");
    process.exit(stale ? 1 : 0);
  }
  writeFileSync(NETWORK_JSON_PATH, json);
  writeFileSync(NETWORK_MODULE_PATH, mod);
  console.log(`network ${net.hash}: ${net.lines.length} lines, ${net.nodes.length} nodes, ${net.edges.length / 2} edges`);
}
