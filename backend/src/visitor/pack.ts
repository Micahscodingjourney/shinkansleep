/**
 * Wave 3 (visitor, docs/WAVE3.md §5): the offline pack, a compact JSON bundle the app downloads once
 * (on hotel wifi) so visitor mode keeps working underground and abroad without data:
 *   - the lines asked for, with their stations in order (the app's `StationCatalog` ids),
 *   - English (romaji) and Japanese names of those stations,
 *   - who runs each line and where its delay certificate or status page is.
 *
 * Static data only: no user data comes in (just line ids), no live data goes out (statuses go stale
 * offline and must never look current). Last-train answers for saved trips are fetched by the app from
 * `GET /v1/last-train` and cached next to the pack on the device.
 */
import { createHash } from "node:crypto";
import { isShinkansenLine, JR_EAST_KANTO_LINES, LINES, type LineId, PRIVATE_LINES, SUBWAY_LINES } from "../types.js";
import { LINE_NAMES, SEQUENCES, STATIONS } from "./catalog.js";
import { type OperatorId, type OperatorInfo, OPERATORS, operatorsOf } from "./operators.js";

export const PACK_VERSION = 1;

export type LineKind = "shinkansen" | "jr" | "subway" | "private";

export interface PackLine {
  id: LineId;
  /** Short English name, e.g. "Tōkaidō" (Shinkansen) or "Yamanote". */
  name: string;
  /** Japanese name, e.g. "東海道" or "山手線". */
  nameJa: string;
  kind: LineKind;
  operators: OperatorId[];
  /** Station ids in line order (through-running stops first). */
  stations: string[];
}

export interface VisitorPack {
  version: number;
  /** Hash of the whole catalog (all lines): the app re-downloads only when this changes. */
  catalogVersion: string;
  generatedAt: string;
  lines: PackLine[];
  /** Station id → [English, Japanese], only stations of `lines`. */
  stations: Record<string, [string, string]>;
  /** Only operators of `lines`. */
  operators: Partial<Record<OperatorId, OperatorInfo>>;
}

export function lineKind(line: LineId): LineKind {
  if (isShinkansenLine(line)) return "shinkansen";
  if ((JR_EAST_KANTO_LINES as readonly string[]).includes(line)) return "jr";
  if ((SUBWAY_LINES as readonly string[]).includes(line)) return "subway";
  if ((PRIVATE_LINES as readonly string[]).includes(line)) return "private";
  return "jr";
}

const hash = (value: unknown, length = 12) => createHash("sha256").update(JSON.stringify(value)).digest("hex").slice(0, length);

export const CATALOG_VERSION = hash({ STATIONS, SEQUENCES, LINE_NAMES, OPERATORS, v: PACK_VERSION });

/** The pack for `lines` (all 49 when empty), in `LINES` order, without duplicates. */
export function buildPack(lines: readonly LineId[], now: Date): VisitorPack {
  const wanted = new Set<LineId>(lines.length ? lines : LINES);
  const packLines: PackLine[] = [];
  const stations: Record<string, [string, string]> = {};
  const operators: Partial<Record<OperatorId, OperatorInfo>> = {};
  for (const id of LINES) {
    if (!wanted.has(id)) continue;
    const ids = [...(SEQUENCES[id] ?? [])];
    const [name, nameJa] = LINE_NAMES[id] ?? [id, ""];
    const ops = operatorsOf(id);
    packLines.push({ id, name, nameJa, kind: lineKind(id), operators: ops, stations: ids });
    for (const s of ids) {
      const names = STATIONS[s];
      if (names) stations[s] = [names[0], names[1]];
    }
    for (const op of ops) operators[op] = OPERATORS[op];
  }
  return { version: PACK_VERSION, catalogVersion: CATALOG_VERSION, generatedAt: now.toISOString(), lines: packLines, stations, operators };
}

/** Entity tag of a pack: changes with the catalog and the set of lines, not with `generatedAt`. */
export function packETag(pack: VisitorPack): string {
  return `"${pack.catalogVersion}-${hash(pack.lines.map((l) => l.id), 8)}"`;
}

export type ParsedLines = { ok: true; lines: LineId[] } | { ok: false; line: string };

/** `lines=tokaido,yamanote` → ids. Empty or missing → []. Unknown id → error naming it. At most 49 ids are read. */
export function parseLines(raw: string | undefined): ParsedLines {
  if (!raw) return { ok: true, lines: [] };
  const out: LineId[] = [];
  for (const part of raw.split(",").slice(0, LINES.length * 2)) {
    const id = part.trim();
    if (!id) continue;
    if (!(LINES as readonly string[]).includes(id)) return { ok: false, line: id.slice(0, 40) };
    if (!out.includes(id as LineId)) out.push(id as LineId);
  }
  return { ok: true, lines: out };
}
