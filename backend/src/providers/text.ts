import type { LineStatusKind } from "../types.js";

/** Collapse whitespace. */
export function clean(s: string): string {
  return s.replace(/\s+/g, " ").trim();
}

/**
 * Extract a delay in minutes from operator free text, e.g.
 *  "delayed by up to 40 minutes", "30 minutes or more", "about 1 hour 20 minutes",
 *  "delays of up to 2 hours", "最大40分", "30分以上", "1時間20分".
 * Returns the largest value mentioned (fail-safe for the user is handled by the app),
 * or null when no number is present.
 */
export function extractDelayMinutes(text: string): number | null {
  const t = text.replace(/[０-９]/g, (d) => String.fromCharCode(d.charCodeAt(0) - 0xfee0));
  const found: number[] = [];

  // English: "1 hour 20 minutes", "2 hours", "40 minutes", "40 min", "1.5 hours"
  const en = /(\d+(?:\.\d+)?)\s*(?:hours?|hrs?)\b(?:\s*(?:and\s*)?(\d+)\s*(?:minutes?|mins?)\b)?|(\d+)\s*(?:minutes?|mins?)\b/gi;
  for (const m of t.matchAll(en)) {
    if (m[1] !== undefined) {
      found.push(Math.round(parseFloat(m[1]) * 60) + (m[2] ? parseInt(m[2], 10) : 0));
    } else if (m[3] !== undefined) {
      found.push(parseInt(m[3], 10));
    }
  }
  // Japanese: "1時間20分", "2時間", "40分"
  const ja = /(\d+)\s*時間(?:\s*(\d+)\s*分)?|(\d+)\s*分/g;
  for (const m of t.matchAll(ja)) {
    if (m[1] !== undefined) found.push(parseInt(m[1], 10) * 60 + (m[2] ? parseInt(m[2], 10) : 0));
    else if (m[3] !== undefined) found.push(parseInt(m[3], 10));
  }
  const plausible = found.filter((n) => n > 0 && n <= 24 * 60);
  return plausible.length ? Math.max(...plausible) : null;
}

const NEGATED = /\b(?:no|without|not)\s+(?:any\s+|major\s+|significant\s+)?(?:delays?|delayed|suspensions?|suspended|disruptions?)\b/gi;
/** Japanese "no delays" phrasing, e.g. Toei's normal text "現在、15分以上の遅延はありません。". */
const NEGATED_JA = /(?:遅延|遅れ|運転見合わせ)(?:は|が|も)?(?:ありません|ございません|なし|出ていません)/g;
const SUSPENDED = /suspend|cancel+ed|cancellations?|not\s+(?:in\s+)?(?:running|operating|in service)|service\s+(?:is\s+|has\s+been\s+)?(?:halted|stopped)|operations?\s+(?:are\s+|have\s+been\s+)?(?:halted|stopped)|運転見合わせ|運休|運転を見合わせ/i;
const DELAYED = /delay|\blate\b|behind schedule|schedules?\s+(?:are\s+|is\s+)?disrupted|遅れ|遅延|ダイヤ(?:が|に)?乱れ/i;
const NORMAL = /normal|on schedule|on time|running\s+(?:as\s+)?(?:normally|scheduled)|平常|通常/i;

/** Classify operator free text. Priority: suspended > delayed > normal > notice. */
export function classifyText(text: string): LineStatusKind {
  const t = text.replace(NEGATED, " ").replace(NEGATED_JA, " ");
  const hadNegation = t !== text;
  if (SUSPENDED.test(t)) return "suspended";
  if (DELAYED.test(t)) return "delayed";
  if (NORMAL.test(text) || hadNegation) return "normal";
  return clean(t).length > 0 ? "notice" : "unknown";
}
