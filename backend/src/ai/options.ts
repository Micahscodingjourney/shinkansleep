import type { ShinkansenLineId as LineId, LineStatusKind } from "../types.js";

/**
 * Curated, human-reviewed options. The analyst may only pick ids from this table; it never invents routes.
 * OWNER REVIEW NEEDED before launch: confirm every alternative is accurate and still operating.
 */
export interface CuratedOption {
  id: string;
  kind: "wait" | "earlier_train" | "later_train" | "alternate_line" | "work_remote";
  textEn: string;
  textJa: string;
  appliesWhen: { kinds: LineStatusKind[]; lines?: LineId[]; minDelay?: number };
}

export const OPTIONS: CuratedOption[] = [
  { id: "wait_update", kind: "wait", textEn: "Wait for the operator's next update before leaving.", textJa: "出発前に運行会社の次の発表を確認してください。", appliesWhen: { kinds: ["delayed", "suspended"] } },
  { id: "later_train", kind: "later_train", textEn: "Consider a later train; reserved seats can usually be changed at the station.", textJa: "後の列車への変更を検討してください。指定席は駅で変更できる場合があります。", appliesWhen: { kinds: ["delayed", "suspended"] } },
  { id: "earlier_train", kind: "earlier_train", textEn: "If trains are still running, an earlier train may avoid worsening delays.", textJa: "列車が動いている場合は、早めの列車で遅れの拡大を避けられることがあります。", appliesWhen: { kinds: ["delayed"] } },
  { id: "work_remote", kind: "work_remote", textEn: "If you can, plan to work remotely or move the first meeting.", textJa: "可能であれば在宅勤務や最初の予定の変更を検討してください。", appliesWhen: { kinds: ["suspended", "delayed"], minDelay: 60 } },
  { id: "air_haneda_itami", kind: "alternate_line", textEn: "Domestic flights between Haneda and Itami/Kansai may be an alternative.", textJa: "羽田〜伊丹・関西の航空便が代替手段になる場合があります。", appliesWhen: { kinds: ["suspended"], lines: ["tokaido"] } },
  { id: "air_haneda_fukuoka", kind: "alternate_line", textEn: "Domestic flights to Fukuoka may be an alternative for long trips.", textJa: "長距離の移動では福岡への航空便が代替手段になる場合があります。", appliesWhen: { kinds: ["suspended"], lines: ["sanyo", "kyushu"] } },
  { id: "conventional_limited_express", kind: "alternate_line", textEn: "Conventional limited express trains may run on parts of the route; check before going.", textJa: "在来線特急が一部区間で運転している場合があります。事前に確認してください。", appliesWhen: { kinds: ["suspended"], lines: ["yamagata", "akita", "hokuriku", "nishiKyushu"] } },
];

/** Options that apply to this line and status. */
export function listOptions(line: LineId, kind: LineStatusKind, delayMinutes: number | null): CuratedOption[] {
  return OPTIONS.filter((o) => {
    const w = o.appliesWhen;
    if (!w.kinds.includes(kind)) return false;
    if (w.lines && !w.lines.includes(line)) return false;
    if (w.minDelay !== undefined && kind !== "suspended" && (delayMinutes ?? 0) < w.minDelay) return false;
    return true;
  });
}
