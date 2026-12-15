/** Line ids — must match `ShinkansenLine` raw values in ios/Shinkansleep/Core/Models.swift. */
export const LINES = [
  "tokaido",
  "sanyo",
  "kyushu",
  "tohoku",
  "yamagata",
  "akita",
  "joetsu",
  "hokuriku",
  "hokkaido",
  "nishiKyushu",
] as const;
export type LineId = (typeof LINES)[number];

export const KINDS = ["normal", "delayed", "suspended", "notice", "unknown"] as const;
export type LineStatusKind = (typeof KINDS)[number];

export interface LineStatus {
  line: LineId;
  kind: LineStatusKind;
  /** Best estimate in minutes; null when the source gives no number. */
  delayMinutes: number | null;
  message: string | null;
  /** "jreast" | "jrcentral" | "jrwest" | "jrkyushu" | "jrhokkaido" | "odpt" | "mock" | "none" */
  source: string;
  /** ISO-8601 UTC, when the backend fetched it. */
  fetchedAt: string;
}

export function isLineId(v: string): v is LineId {
  return (LINES as readonly string[]).includes(v);
}

export function unknownStatus(line: LineId, source: string, message: string, fetchedAt: Date): LineStatus {
  return { line, kind: "unknown", delayMinutes: null, message, source, fetchedAt: fetchedAt.toISOString() };
}
