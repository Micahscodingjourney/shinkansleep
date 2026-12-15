import { LINE_NAMES, STATIONS } from "./places.js";

export const CAUSES = [
  "signal", "power", "rolling_stock", "track", "snow", "wind", "rain", "earthquake",
  "person_injury", "animal", "obstacle", "inspection", "congestion", "other",
] as const;
export type CauseCategory = (typeof CAUSES)[number];

/** Bilingual lexicon: [pattern, weight]. Specific phrases weigh more than generic words. */
const LEXICON: Record<Exclude<CauseCategory, "other">, [RegExp, number][]> = {
  signal: [[/信号/, 2.5], [/signal/i, 2.5], [/ATC|転てつ機|ポイント故障|switch (failure|problem)|point failure/i, 2]],
  power: [[/停電/, 3], [/架線(トラブル|の不具合|切断|故障)/, 3], [/架線/, 1.2], [/変電|送電|電力/, 2], [/power (outage|failure|supply)|blackout/i, 3], [/overhead (wire|line)/i, 1.2]],
  rolling_stock: [[/車両(故障|の不具合|点検|トラブル)/, 3], [/(vehicle|train|rolling stock|car) (malfunction|failure|breakdown|problem|trouble)/i, 3], [/ドア(の)?(故障|不具合)|door (malfunction|problem)/i, 2]],
  track: [[/レール|線路の(不具合|異常|損傷)|軌道/, 2.5], [/rail (defect|break|problem)|track (defect|problem|damage)/i, 2.5]],
  snow: [[/大雪|降雪|積雪|雪/, 3], [/snow/i, 3]],
  wind: [[/強風|突風|暴風/, 3], [/(strong|high|gusty) winds?|gusts?|storm-force/i, 3]],
  rain: [[/大雨|豪雨|雨量|降雨/, 3], [/heavy rain|rainfall|downpour/i, 3], [/台風|typhoon/i, 1.5]],
  earthquake: [[/地震/, 4], [/earthquake|seismic|tremor/i, 4]],
  person_injury: [[/人身事故|お客様(が)?(線路|ホーム)/, 4], [/(passenger|person) (injury|was hit|being hit|hit by)|injury accident|struck by a train/i, 4]],
  animal: [[/動物|鹿|シカ|イノシシ|熊|クマ|鳥/, 3], [/animal|deer|boar|bear|bird strike/i, 3]],
  obstacle: [[/倒木|飛来物|支障物|落下物|障害物/, 3.5], [/fallen tree|foreign object|obstacle|debris|flying object/i, 3.5]],
  inspection: [[/点検/, 1.5], [/(安全)?確認/, 0.8], [/inspect|check(ing|ed)? the track|safety check/i, 1.5]],
  congestion: [[/混雑|乗降に時間|お客様の(集中|対応)/, 2.5], [/congestion|crowding|large number of passengers/i, 2.5]],
};

export interface CauseResult {
  cause: CauseCategory;
  confidence: number;
  matched: string[];
}

/**
 * Lexicon cause classifier. Scores each cause by summed pattern weights; ambiguous (top two within 25%) or
 * weak (< 1.5) evidence -> "other" (the Claude loop may refine "other").
 */
/** Place names that contain lexicon characters (熊本 "bear", 鹿児島 "deer", 鳥栖 "bird"): masked before matching. */
const PLACE_NAMES = [
  ...new Set([...Object.values(STATIONS).flatMap((s) => s.flatMap(([en, ja]) => [ja, en])), ...Object.values(LINE_NAMES).flat(), "鳥栖", "鹿島", "熊谷", "鳥取", "Kumagaya", "Tosu"]),
].sort((a, b) => b.length - a.length);

function maskPlaces(text: string): string {
  let t = text;
  for (const p of PLACE_NAMES) if (t.includes(p)) t = t.split(p).join(" ");
  return t;
}

export function classifyCause(text: string): CauseResult {
  const t = maskPlaces(text.normalize("NFKC"));
  const scores = new Map<CauseCategory, number>();
  const matched: string[] = [];
  for (const [cause, pats] of Object.entries(LEXICON) as [CauseCategory, [RegExp, number][]][]) {
    for (const [re, w] of pats) {
      const m = re.exec(t);
      if (!m) continue;
      scores.set(cause, (scores.get(cause) ?? 0) + w);
      matched.push(m[0]);
    }
  }
  // An earthquake or weather causes the inspection; inspection alone is the cause only without them.
  if ((scores.get("earthquake") ?? 0) > 0 || (scores.get("snow") ?? 0) > 0 || (scores.get("wind") ?? 0) > 0 || (scores.get("rain") ?? 0) > 0) scores.delete("inspection");
  const ranked = [...scores.entries()].sort((a, b) => b[1] - a[1]);
  const total = ranked.reduce((s, [, v]) => s + v, 0);
  const top = ranked[0];
  if (!top || top[1] < 1.5) return { cause: "other", confidence: 0, matched };
  const second = ranked[1]?.[1] ?? 0;
  if (second >= top[1] * 0.75) return { cause: "other", confidence: Math.round((top[1] / total) * 100) / 100, matched };
  return { cause: top[0], confidence: Math.round((top[1] / total) * 100) / 100, matched };
}

/** Sentence (from the given texts) that contains a matched lexicon term: evidence quotes for the rules analyst. */
export function evidenceSentences(texts: readonly string[], matched: readonly string[], max = 2): string[] {
  const out: string[] = [];
  for (const text of texts) {
    for (const sentence of text.split(/(?<=[。.!?])\s*/)) {
      if (out.length >= max) return out;
      const s = sentence.trim();
      if (s && matched.some((m) => s.normalize("NFKC").includes(m)) && !out.includes(s)) out.push(s.slice(0, 160));
    }
  }
  return out;
}
