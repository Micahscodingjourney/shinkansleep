/**
 * Line ids — must match `ShinkansenLine` raw values in ios/Shinkansleep/Core/Models.swift.
 * The Shinkansen came first; Tokyo-area commuter lines (JR East, Tokyo Metro, Toei and the
 * private lines between Yokohama and Tokyo) were added later. Older apps skip ids they don't know.
 */
export const SHINKANSEN_LINES = [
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
export type ShinkansenLineId = (typeof SHINKANSEN_LINES)[number];

/** JR East Tokyo-area (Kanto) lines, read from traininfo.jreast.co.jp/train_info/e/kanto.aspx. */
export const JR_EAST_KANTO_LINES = [
  "yamanote", // JY
  "keihinTohoku", // JK (Keihin-Tōhoku / Negishi)
  "saikyo", // JA
  "shonanShinjuku", // JS
  "uenoTokyo", // Ueno-Tōkyō Line
  "tokaidoLine", // JT (conventional Tōkaidō Line, not the Shinkansen)
  "yokosuka", // JO
  "chuoRapid", // JC
  "chuoSobuLocal", // JB
  "sobuRapid", // JO
  "keiyo", // JE
  "musashino", // JM
  "nambu", // JN
  "yokohamaLine", // JH
  "jobanRapid", // JJ
  "jobanLocal", // JL
  "utsunomiya", // JU
  "takasaki", // JU
  "tokyoMonorail", // MO
] as const;

/** Tokyo subway lines (Tokyo Metro + Toei), read from ODPT. */
export const SUBWAY_LINES = [
  "metroGinza",
  "metroMarunouchi",
  "metroHibiya",
  "metroTozai",
  "metroChiyoda",
  "metroYurakucho",
  "metroHanzomon",
  "metroNamboku",
  "metroFukutoshin",
  "toeiAsakusa",
  "toeiMita",
  "toeiShinjuku",
  "toeiOedo",
] as const;

/** Private lines between Yokohama and Tokyo, read from ODPT. */
export const PRIVATE_LINES = [
  "tokyuToyoko",
  "tokyuMeguro",
  "tokyuDenEnToshi",
  "keikyuMain",
  "minatomirai",
  "sotetsuMain",
  "yokohamaBlue",
] as const;

export const LINES = [...SHINKANSEN_LINES, ...JR_EAST_KANTO_LINES, ...SUBWAY_LINES, ...PRIVATE_LINES] as const;
export type LineId = (typeof LINES)[number];

export function isShinkansenLine(v: string): v is ShinkansenLineId {
  return (SHINKANSEN_LINES as readonly string[]).includes(v);
}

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
