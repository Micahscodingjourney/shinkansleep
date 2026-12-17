import { SHINKANSEN_LINES as LINES, type ShinkansenLineId as LineId } from "../types.js";
import { LINE_NAMES, STATIONS } from "./places.js";

/**
 * TypeScript port of the Swift grounding checker (docs/AI.md 2.4): numbers in model-facing text must come
 * from the fact sheet. Shared test vectors: backend/test/fixtures/grounding-vectors.json.
 */
export type FactValue =
  | { type: "int"; value: number }
  | { type: "minutes"; value: number }
  | { type: "percent"; value: number }
  | { type: "clock"; hour: number; minute: number }
  | { type: "text"; value: string }
  | { type: "line"; value: LineId };

export type Fact = { id: string } & FactValue;

export interface GroundingReport {
  ok: boolean;
  unsupportedNumbers: string[];
  unsupportedEntities: string[];
  forbiddenClaims: string[];
}

/** Every integer the text may mention, with derived forms (24h and 12h hour, minute, hhmm, h+m for long minutes). */
export function allowedNumbers(facts: readonly Fact[]): Set<number> {
  const s = new Set<number>();
  for (const f of facts) {
    switch (f.type) {
      case "int":
      case "percent":
        s.add(f.value);
        break;
      case "minutes":
        s.add(f.value);
        if (f.value >= 60) {
          s.add(Math.floor(f.value / 60));
          if (f.value % 60) s.add(f.value % 60);
        }
        break;
      case "clock":
        s.add(f.hour);
        s.add(f.hour % 12 === 0 ? 12 : f.hour % 12);
        s.add(f.minute);
        s.add(f.hour * 100 + f.minute);
        break;
      case "text":
        for (const m of extractNumbers(f.value)) s.add(m.value);
        break;
      case "line":
        break;
    }
  }
  return s;
}

const KANJI_DIGIT: Record<string, number> = { "〇": 0, "零": 0, "一": 1, "二": 2, "三": 3, "四": 4, "五": 5, "六": 6, "七": 7, "八": 8, "九": 9 };
const KANJI_UNIT: Record<string, number> = { "十": 10, "百": 100, "千": 1000 };

/** Parse a kanji numeral up to 9999 ("二十五" = 25, "三十" = 30, "千二百" = 1200). */
export function parseKanjiNumber(s: string): number | null {
  let total = 0;
  let digit = -1;
  for (const ch of s) {
    if (ch in KANJI_DIGIT) {
      digit = digit < 0 ? KANJI_DIGIT[ch]! : digit * 10 + KANJI_DIGIT[ch]!;
    } else if (ch in KANJI_UNIT) {
      total += (digit < 0 ? 1 : digit) * KANJI_UNIT[ch]!;
      digit = -1;
    } else return null;
  }
  return total + (digit < 0 ? 0 : digit);
}

/** Common words that contain kanji numerals but are not numbers. */
const KANJI_IDIOMS = ["一部", "一時", "一旦", "一斉", "一般", "一方", "一度", "一緒", "一律", "唯一", "統一", "万一", "一応", "一切", "一層", "一定", "一番", "一本", "一様", "一連", "一刻", "同一", "一日も早く", "第一", "一人ひとり"];
/** Proper nouns that contain kanji numerals (九州, 三島, 八戸, 一ノ関, 七戸十和田 ...). */
const NUMERAL_NAMES = [
  ...new Set([
    ...Object.values(LINE_NAMES).flat(),
    ...Object.values(STATIONS).flatMap((s) => s.map(([, ja]) => ja)),
    "九州", "四国", "七戸十和田", "二戸", "三河安城", "三原", "新八代", "八代", "九段", "十和田", "五稜郭",
  ]),
]
  .filter((n) => /[〇零一二三四五六七八九十百千]/.test(n))
  .sort((a, b) => b.length - a.length);
const SMALL = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen"];
const TENS = ["", "", "twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety"];

export interface NumberMention {
  raw: string;
  value: number;
}

/** Every numeric mention: digits (incl. full-width), clocks, kanji numerals, English number words, half/quarter. */
export function extractNumbers(text: string): NumberMention[] {
  const out: NumberMention[] = [];
  let t = text.normalize("NFKC");
  // Idioms first (masked so their numerals are not read).
  for (const w of [...NUMERAL_NAMES, ...KANJI_IDIOMS]) t = t.split(w).join("　".repeat(w.length));
  t = t.replace(/十分(?=[にな注で])/g, "　　"); // 十分に / 十分な = "sufficiently"
  // 時半 = :30
  t = t.replace(/時半/g, () => {
    out.push({ raw: "半", value: 30 });
    return "時　";
  });
  for (const m of t.matchAll(/half an hour|half-hour/gi)) out.push({ raw: m[0], value: 30 });
  for (const m of t.matchAll(/\bquarter\b/gi)) out.push({ raw: m[0], value: 15 });
  t = t.replace(/half an hour|half-hour|\bquarter\b/gi, " ");
  for (const m of t.matchAll(/\d+(?:[.,]\d+)?/g)) {
    const v = Number(m[0].replace(",", ""));
    if (Number.isFinite(v)) out.push({ raw: m[0], value: v });
  }
  for (const m of t.matchAll(/[〇零一二三四五六七八九十百千]+/g)) {
    const v = parseKanjiNumber(m[0]);
    if (v !== null) out.push({ raw: m[0], value: v });
  }
  const lower = t.toLowerCase();
  const wordRe = new RegExp(`\\b(${TENS.filter(Boolean).join("|")})(?:[- ](${SMALL.slice(1, 10).join("|")}))?\\b|\\b(${SMALL.join("|")})\\b`, "g");
  for (const m of lower.matchAll(wordRe)) {
    if (m[1]) out.push({ raw: m[0], value: TENS.indexOf(m[1]) * 10 + (m[2] ? SMALL.indexOf(m[2]) : 0) });
    else if (m[3]) out.push({ raw: m[0], value: SMALL.indexOf(m[3]) });
  }
  return out;
}

/** Raw digits or number words in model output before slot filling (models must use {slots}). */
export function rawNumbers(text: string): string[] {
  const withoutSlots = text.replace(/\{[a-zA-Z]+\}/g, " ");
  return extractNumbers(withoutSlots).map((m) => m.raw);
}

const SUSPEND_WORDS = [/suspend/i, /cancel/i, /運転見合わせ|運転を見合わせ/, /運休/];
const GUARANTEE_WORDS = [/guarantee/i, /definitely/i, /\bcertainly\b/i, /必ず/, /確実に/, /保証/];
const ALARM_WORDS = [/\balarm\b/i, /\bsleep\b/i, /\bwake\b/i, /\bsnooze\b/i, /アラーム/, /目覚まし/, /寝坊|二度寝|睡眠|起床/];

export interface CheckContext {
  statusKind?: string;
  line?: LineId;
  /** Extra forbidden patterns (e.g. alarm instructions for the analyst). */
  forbidAlarmTalk?: boolean;
  /** Names that may appear even if they are other lines' names (from selected options). */
  allowedEntityText?: string;
}

/** Number consistency + entity + forbidden-claim check of final text against facts. */
export function checkGrounding(text: string, facts: readonly Fact[], ctx: CheckContext = {}): GroundingReport {
  const allowed = allowedNumbers(facts);
  const unsupportedNumbers = extractNumbers(text).filter((m) => !allowed.has(m.value)).map((m) => m.raw);
  const lineFact = (facts.find((f) => f.type === "line") as { value: LineId } | undefined)?.value ?? ctx.line;
  const unsupportedEntities: string[] = [];
  // Remove the line's own names first ("Nishi-Kyushu" contains "Kyushu").
  let scrubbed = text;
  const own = lineFact ? [...LINE_NAMES[lineFact], `${LINE_NAMES[lineFact][0]} Shinkansen`] : [];
  for (const name of own.sort((a, b) => b.length - a.length)) scrubbed = scrubbed.split(name).join(" ");
  for (const l of LINES) {
    if (l === lineFact) continue;
    for (const name of LINE_NAMES[l]) {
      if (scrubbed.includes(name) && !(ctx.allowedEntityText ?? "").includes(name)) unsupportedEntities.push(name);
    }
  }
  const statusKind = ctx.statusKind ?? (facts.find((f) => f.id === "statusKind" && f.type === "text") as { value: string } | undefined)?.value;
  const forbiddenClaims: string[] = [];
  if (statusKind !== "suspended") for (const re of SUSPEND_WORDS) { const m = re.exec(text); if (m) forbiddenClaims.push(m[0]); }
  for (const re of GUARANTEE_WORDS) { const m = re.exec(text); if (m) forbiddenClaims.push(m[0]); }
  if (ctx.forbidAlarmTalk) for (const re of ALARM_WORDS) { const m = re.exec(text); if (m) forbiddenClaims.push(m[0]); }
  return {
    ok: !unsupportedNumbers.length && !unsupportedEntities.length && !forbiddenClaims.length,
    unsupportedNumbers,
    unsupportedEntities: [...new Set(unsupportedEntities)],
    forbiddenClaims,
  };
}
