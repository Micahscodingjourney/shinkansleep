import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import { buildNetwork, formatNetwork, formatNetworkModule, NETWORK_JSON_PATH, NETWORK_MODULE_PATH, networkHash, parseOwnTrack, SWIFT_CATALOG, THROUGH_RUNNING } from "../../src/ml/graph/generate.js";
import { network } from "../../src/ml/graph/network.js";
import { NETWORK_DATA } from "../../src/ml/graph/networkData.js";
import { LINES } from "../../src/types.js";

const swift = readFileSync(SWIFT_CATALOG, "utf8");
const json = JSON.parse(readFileSync(NETWORK_JSON_PATH, "utf8"));

describe("network.json (static Tokyo rail graph)", () => {
  it("is exactly what the generator makes from StationCatalog.swift (regenerate: npx tsx src/ml/graph/generate.ts)", () => {
    const fresh = buildNetwork(swift);
    expect(readFileSync(NETWORK_JSON_PATH, "utf8")).toBe(formatNetwork(fresh));
    expect(readFileSync(NETWORK_MODULE_PATH, "utf8")).toBe(formatNetworkModule(fresh));
    expect(NETWORK_DATA).toEqual(json);
  });

  it("has every line in LINES order and unique node ids that are catalog stations of their line", () => {
    expect(json.lines).toEqual([...LINES]);
    expect(new Set(json.nodes).size).toBe(json.nodes.length);
    const seqs = parseOwnTrack(swift);
    for (const id of json.nodes as string[]) {
      const [line, station] = id.split(":") as [(typeof LINES)[number], string];
      expect(seqs.get(line), id).toContain(station);
    }
    // Every catalog station of every line is a node.
    let total = 0;
    for (const line of LINES) total += new Set(seqs.get(line)).size;
    expect(json.nodes.length).toBe(total);
  });

  it("is symmetric: every directed edge has its reverse with the same kind, no self loops, no duplicates", () => {
    const set = new Map<string, number>();
    for (const [a, b, k] of json.edges as [number, number, number][]) {
      expect(a).not.toBe(b);
      expect(a >= 0 && a < json.nodes.length && b >= 0 && b < json.nodes.length).toBe(true);
      expect(k >= 0 && k < json.edgeKinds.length).toBe(true);
      expect(set.has(`${a}|${b}`)).toBe(false);
      set.set(`${a}|${b}`, k);
    }
    for (const [key, k] of set) {
      const [a, b] = key.split("|");
      expect(set.get(`${b}|${a}`), key).toBe(k);
    }
  });

  it("carries a hash over its structure", () => {
    expect(json.hash).toBe(networkHash(json));
    expect(json.hash).toMatch(/^[0-9a-f]{16}$/);
  });

  it("links consecutive stations, the Yamanote loop, transfers and the through-running pairs", () => {
    const net = network();
    const kind = (a: string, b: string) => {
      const i = net.nodeIndex.get(a)!;
      const j = net.nodeIndex.get(b)!;
      const e = (json.edges as [number, number, number][]).find(([x, y]) => x === i && y === j);
      return e ? json.edgeKinds[e[2]] : null;
    };
    expect(kind("yamanote:tokyo", "yamanote:kanda")).toBe("line");
    expect(kind("yamanote:yurakucho", "yamanote:tokyo")).toBe("line");
    expect(kind("yamanote:tokyo", "chuoRapid:tokyo")).toBe("transfer");
    expect(kind("metroMarunouchi:otemachi", "metroTozai:otemachi")).toBe("transfer");
    expect(kind("metroTozai:otemachi", "yamanote:tokyo")).toBe("walk");
    expect(kind("metroFukutoshin:shibuya", "tokyuToyoko:shibuya")).toBe("through");
    expect(kind("metroHanzomon:shibuya", "tokyuDenEnToshi:shibuya")).toBe("through");
    expect(kind("toeiAsakusa:sengakuji", "keikyuMain:sengakuji")).toBe("through");
    expect(kind("toeiMita:meguro", "tokyuMeguro:meguro")).toBe("through");
    expect(kind("shonanShinjuku:omiya", "utsunomiya:omiya")).toBe("through");
    expect(kind("uenoTokyo:tokyo", "tokaidoLine:tokyo")).toBe("through");
    for (const [a, b, s] of THROUGH_RUNNING) expect(kind(`${a}:${s}`, `${b}:${s}`), `${a}-${b}`).toBe("through");
    expect(kind("yamanote:tokyo", "yamanote:ueno")).toBeNull();
  });

  it("connects every Tokyo-area line into one component", () => {
    const net = network();
    const seen = new Set<number>([net.lineIndex.get("yamanote")!]);
    const queue = [...seen];
    while (queue.length) {
      const l = queue.pop()!;
      for (const link of net.lineLinks.get(l) ?? []) if (!seen.has(link.to)) {
        seen.add(link.to);
        queue.push(link.to);
      }
    }
    // Every line, Shinkansen included (Tōkaidō at Tōkyō, then on to Kyūshū), except the isolated Nishi-Kyūshū.
    const missing = net.lines.filter((_, i) => !seen.has(i));
    expect(missing).toEqual(["nishiKyushu"]);
  });

  it("builds a row-stochastic-like normalized adjacency (symmetric, positive)", () => {
    const net = network();
    const at = (i: number, j: number) => {
      for (let p = net.rowPtr[i]!; p < net.rowPtr[i + 1]!; p++) if (net.colIdx[p] === j) return net.val[p]!;
      return 0;
    };
    const i = net.nodeIndex.get("yamanote:shibuya")!;
    const j = net.nodeIndex.get("metroGinza:shibuya")!;
    expect(at(i, j)).toBeGreaterThan(0);
    expect(at(i, j)).toBeCloseTo(at(j, i), 12);
    expect(at(i, i)).toBeGreaterThan(0);
  });
});
