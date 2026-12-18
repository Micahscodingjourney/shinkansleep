/**
 * Wave 3 (visitor, docs/WAVE3.md §5): reads the iOS app's station catalog and line names out of the Swift
 * sources, so the offline pack (`GET /v1/visitor/pack`) ships exactly the ids and names the app uses.
 *
 * Used by `genCatalog.ts` (writes `catalog.ts`) and by test/visitor.test.ts (fails when the two drift apart).
 * Pure string parsing, no Swift toolchain needed.
 */

export interface SwiftStationRow {
  id: string;
  en: string;
  ja: string;
  major: boolean;
}

export interface SwiftCatalog {
  stations: SwiftStationRow[];
  /** Line id → station ids in order (through-running prefix + own track), like `StationCatalog.sequences`. */
  sequences: Record<string, string[]>;
  /** Line id → short English name (`ShinkansenLine.englishName`). */
  englishNames: Record<string, string>;
  /** Line id → Japanese name (`ShinkansenLine.japaneseName`). */
  japaneseNames: Record<string, string>;
}

/** The text between `start` and the first `end` after it (throws when missing: the Swift file changed shape). */
function between(text: string, start: string, end: string): string {
  const i = text.indexOf(start);
  if (i < 0) throw new Error(`swiftCatalog: "${start}" not found`);
  const j = text.indexOf(end, i + start.length);
  if (j < 0) throw new Error(`swiftCatalog: end of "${start}" not found`);
  return text.slice(i + start.length, j);
}

function lineLists(block: string): Record<string, string[]> {
  const out: Record<string, string[]> = {};
  for (const m of block.matchAll(/\.([A-Za-z]+):\s*\[([^\]]*)\]/g)) {
    out[m[1]!] = [...m[2]!.matchAll(/"([^"]+)"/g)].map((x) => x[1]!);
  }
  return out;
}

function switchNames(block: string): Record<string, string> {
  const out: Record<string, string> = {};
  for (const m of block.matchAll(/case \.([A-Za-z]+):\s*"([^"]+)"/g)) out[m[1]!] = m[2]!;
  return out;
}

/** Parses `StationCatalog.swift` and `Models.swift`. */
export function parseSwiftCatalog(stationCatalogSwift: string, modelsSwift: string): SwiftCatalog {
  const rowsBlock = between(stationCatalogSwift, "private static let rows: [Row] = [", "\n    ]\n");
  const stations: SwiftStationRow[] = [];
  for (const m of rowsBlock.matchAll(/\("([a-z0-9-]+)",\s*"([^"]+)",\s*"([^"]+)",\s*"([^"]+)",\s*(true|false)\)/g)) {
    stations.push({ id: m[1]!, en: m[2]!, ja: m[3]!, major: m[5] === "true" });
  }
  const own = lineLists(between(stationCatalogSwift, "ownTrackSequences: [ShinkansenLine: [String]] = [", "\n    ]\n"));
  const prefixes = lineLists(between(stationCatalogSwift, "throughPrefixes: [ShinkansenLine: [String]] = [", "\n    ]\n"));
  const sequences: Record<string, string[]> = {};
  for (const [line, ids] of Object.entries(own)) sequences[line] = [...(prefixes[line] ?? []), ...ids];
  const englishNames = switchNames(between(modelsSwift, "var englishName: String {", "\n    }\n"));
  const japaneseNames = switchNames(between(modelsSwift, "var japaneseName: String {", "\n    }\n"));
  return { stations, sequences, englishNames, japaneseNames };
}
