import type { LineId, LineStatusKind } from "../types.js";

/**
 * Curated, human-reviewed options. The analyst may only pick ids from this table; it never invents routes.
 * Owner approved 2026-12-18. Commuter alternatives (added the same day) name only parallel lines that
 * run today; they say "may" because a disruption often spills onto the parallel line too.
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
  { id: "furikae_commuter", kind: "alternate_line", textEn: "If you have a commuter pass or a paper ticket, ask station staff whether substitute transport (振替輸送) is in effect on parallel lines.", textJa: "定期券やきっぷをお持ちの場合は、並行する路線で振替輸送が実施されているか駅係員に確認してください。", appliesWhen: { kinds: ["suspended", "delayed"], lines: ["yamanote", "keihinTohoku", "saikyo", "shonanShinjuku", "uenoTokyo", "tokaidoLine", "yokosuka", "chuoRapid", "chuoSobuLocal", "sobuRapid", "keiyo", "musashino", "nambu", "yokohamaLine", "metroGinza", "metroMarunouchi", "metroHibiya", "metroTozai", "metroChiyoda", "metroYurakucho", "metroHanzomon", "metroNamboku", "metroFukutoshin", "toeiAsakusa", "toeiMita", "toeiShinjuku", "toeiOedo", "tokyuToyoko", "tokyuMeguro", "tokyuDenEnToshi", "keikyuMain", "minatomirai", "sotetsuMain", "yokohamaBlue"], minDelay: 15 } },
  { id: "alt_yamanote_keihin", kind: "alternate_line", textEn: "Between Tabata and Shinagawa, the Yamanote and Keihin-Tōhoku lines run side by side; the other one may still be running.", textJa: "田端〜品川間は山手線と京浜東北線が並行しています。もう一方が運転している場合があります。", appliesWhen: { kinds: ["suspended", "delayed"], lines: ["yamanote", "keihinTohoku"], minDelay: 15 } },
  { id: "alt_tokyo_yokohama", kind: "alternate_line", textEn: "Between Tokyo/Shinagawa and Yokohama, the Tōkaidō Line, Yokosuka Line, Keihin-Tōhoku Line and Keikyū run in parallel.", textJa: "東京・品川〜横浜間は東海道線・横須賀線・京浜東北線・京急線が並行しています。", appliesWhen: { kinds: ["suspended", "delayed"], lines: ["tokaidoLine", "yokosuka", "keihinTohoku", "keikyuMain"], minDelay: 15 } },
  { id: "alt_shibuya_yokohama", kind: "alternate_line", textEn: "Between Shibuya and Yokohama, the Tōkyū Tōyoko Line and the Shōnan-Shinjuku Line are alternatives to each other.", textJa: "渋谷〜横浜間は東急東横線と湘南新宿ラインが代替手段になります。", appliesWhen: { kinds: ["suspended", "delayed"], lines: ["tokyuToyoko", "shonanShinjuku"], minDelay: 15 } },
  { id: "alt_osaki_omiya", kind: "alternate_line", textEn: "Between Ōsaki/Shinjuku and Ōmiya, the Saikyō Line and Shōnan-Shinjuku Line run in parallel; Ueno-Tōkyō and Keihin-Tōhoku lines also reach Ōmiya.", textJa: "大崎・新宿〜大宮間は埼京線と湘南新宿ラインが並行し、上野東京ラインや京浜東北線も大宮へ向かいます。", appliesWhen: { kinds: ["suspended", "delayed"], lines: ["saikyo", "shonanShinjuku", "uenoTokyo", "keihinTohoku"], minDelay: 15 } },
  { id: "alt_chuo", kind: "alternate_line", textEn: "Between Ochanomizu and Mitaka, the Chūō Rapid and Chūō-Sōbu local lines run in parallel; between Tokyo and Shinjuku the Marunouchi Line is an option.", textJa: "御茶ノ水〜三鷹間は中央線快速と中央・総武線各駅停車が並行し、東京〜新宿間は丸ノ内線も利用できます。", appliesWhen: { kinds: ["suspended", "delayed"], lines: ["chuoRapid", "chuoSobuLocal", "metroMarunouchi"], minDelay: 15 } },
  { id: "alt_sobu_east", kind: "alternate_line", textEn: "Toward Funabashi and Chiba, the Sōbu Rapid, Chūō-Sōbu local, Keiyō and Tōzai lines are alternatives to each other.", textJa: "船橋・千葉方面は総武快速線・中央総武線各駅停車・京葉線・東西線が代替手段になります。", appliesWhen: { kinds: ["suspended", "delayed"], lines: ["sobuRapid", "chuoSobuLocal", "keiyo", "metroTozai"], minDelay: 15 } },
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
