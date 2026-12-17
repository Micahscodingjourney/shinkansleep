import type { LineId } from "../types.js";

/**
 * Stations along each line (en, ja). Used for place extraction from operator texts. Commuter lines have no
 * station table yet (their incidents get `place: null`).
 */
export const STATIONS: Partial<Record<LineId, [string, string][]>> = {
  tokaido: [["Tokyo", "東京"], ["Shinagawa", "品川"], ["Shin-Yokohama", "新横浜"], ["Odawara", "小田原"], ["Atami", "熱海"], ["Mishima", "三島"], ["Shizuoka", "静岡"], ["Hamamatsu", "浜松"], ["Toyohashi", "豊橋"], ["Nagoya", "名古屋"], ["Gifu-Hashima", "岐阜羽島"], ["Maibara", "米原"], ["Kyoto", "京都"], ["Shin-Osaka", "新大阪"]],
  sanyo: [["Shin-Osaka", "新大阪"], ["Shin-Kobe", "新神戸"], ["Himeji", "姫路"], ["Okayama", "岡山"], ["Fukuyama", "福山"], ["Hiroshima", "広島"], ["Tokuyama", "徳山"], ["Shin-Yamaguchi", "新山口"], ["Kokura", "小倉"], ["Hakata", "博多"]],
  kyushu: [["Hakata", "博多"], ["Kurume", "久留米"], ["Kumamoto", "熊本"], ["Shin-Yatsushiro", "新八代"], ["Izumi", "出水"], ["Sendai", "川内"], ["Kagoshima-Chuo", "鹿児島中央"]],
  tohoku: [["Tokyo", "東京"], ["Omiya", "大宮"], ["Utsunomiya", "宇都宮"], ["Koriyama", "郡山"], ["Fukushima", "福島"], ["Sendai", "仙台"], ["Ichinoseki", "一ノ関"], ["Morioka", "盛岡"], ["Hachinohe", "八戸"], ["Shin-Aomori", "新青森"]],
  yamagata: [["Fukushima", "福島"], ["Yonezawa", "米沢"], ["Yamagata", "山形"], ["Tendo", "天童"], ["Murayama", "村山"], ["Shinjo", "新庄"]],
  akita: [["Morioka", "盛岡"], ["Tazawako", "田沢湖"], ["Kakunodate", "角館"], ["Omagari", "大曲"], ["Akita", "秋田"]],
  joetsu: [["Omiya", "大宮"], ["Takasaki", "高崎"], ["Echigo-Yuzawa", "越後湯沢"], ["Nagaoka", "長岡"], ["Tsubame-Sanjo", "燕三条"], ["Niigata", "新潟"]],
  hokuriku: [["Takasaki", "高崎"], ["Karuizawa", "軽井沢"], ["Nagano", "長野"], ["Joetsumyoko", "上越妙高"], ["Toyama", "富山"], ["Kanazawa", "金沢"], ["Fukui", "福井"], ["Tsuruga", "敦賀"]],
  hokkaido: [["Shin-Aomori", "新青森"], ["Okutsugaru-Imabetsu", "奥津軽いまべつ"], ["Kikonai", "木古内"], ["Shin-Hakodate-Hokuto", "新函館北斗"]],
  nishiKyushu: [["Takeo-Onsen", "武雄温泉"], ["Ureshino-Onsen", "嬉野温泉"], ["Shin-Omura", "新大村"], ["Isahaya", "諫早"], ["Nagasaki", "長崎"]],
};

/** Line names (en, ja) for entity checks. */
export const LINE_NAMES: Record<LineId, string[]> = {
  tokaido: ["Tokaido", "Tōkaidō", "東海道"],
  sanyo: ["Sanyo", "San'yo", "Sanyō", "San'yō", "山陽"],
  kyushu: ["Kyushu Shinkansen", "Kyūshū Shinkansen", "九州新幹線"],
  tohoku: ["Tohoku", "Tōhoku", "東北"],
  yamagata: ["Yamagata Shinkansen", "山形新幹線"],
  akita: ["Akita Shinkansen", "秋田新幹線"],
  joetsu: ["Joetsu", "Jōetsu", "上越"],
  hokuriku: ["Hokuriku", "北陸"],
  hokkaido: ["Hokkaido Shinkansen", "Hokkaidō Shinkansen", "北海道新幹線"],
  nishiKyushu: ["Nishi-Kyushu", "Nishi-Kyūshū", "西九州"],
  // Commuter lines: names with "Line"/線 so station names (Takasaki, Utsunomiya, Yokohama ...) never match.
  yamanote: ["Yamanote Line", "山手線"],
  keihinTohoku: ["Keihin-Tohoku Line", "Keihin-Tōhoku Line", "京浜東北線"],
  saikyo: ["Saikyo Line", "Saikyō Line", "埼京線"],
  shonanShinjuku: ["Shonan-Shinjuku Line", "Shōnan-Shinjuku Line", "湘南新宿ライン"],
  uenoTokyo: ["Ueno-Tokyo Line", "Ueno-Tōkyō Line", "上野東京ライン"],
  tokaidoLine: ["Tokaido Line", "Tōkaidō Line", "東海道線"],
  yokosuka: ["Yokosuka Line", "横須賀線"],
  chuoRapid: ["Chuo Line Rapid", "Chūō Line Rapid", "Chuo Rapid", "中央線快速"],
  chuoSobuLocal: ["Chuo-Sobu Line", "Chūō-Sōbu Line", "中央・総武線", "中央総武線"],
  sobuRapid: ["Sobu Line Rapid", "Sōbu Line Rapid", "Sobu Rapid", "総武快速線"],
  keiyo: ["Keiyo Line", "Keiyō Line", "京葉線"],
  musashino: ["Musashino Line", "武蔵野線"],
  nambu: ["Nambu Line", "Nanbu Line", "南武線"],
  yokohamaLine: ["Yokohama Line", "横浜線"],
  jobanRapid: ["Joban Line Rapid", "Jōban Line Rapid", "常磐線快速"],
  jobanLocal: ["Joban Line Local", "Jōban Line Local", "常磐線各駅停車"],
  utsunomiya: ["Utsunomiya Line", "宇都宮線"],
  takasaki: ["Takasaki Line", "高崎線"],
  tokyoMonorail: ["Tokyo Monorail", "東京モノレール"],
  metroGinza: ["Ginza Line", "銀座線"],
  metroMarunouchi: ["Marunouchi Line", "丸ノ内線"],
  metroHibiya: ["Hibiya Line", "日比谷線"],
  metroTozai: ["Tozai Line", "Tōzai Line", "東西線"],
  metroChiyoda: ["Chiyoda Line", "千代田線"],
  metroYurakucho: ["Yurakucho Line", "Yūrakuchō Line", "有楽町線"],
  metroHanzomon: ["Hanzomon Line", "Hanzōmon Line", "半蔵門線"],
  metroNamboku: ["Namboku Line", "南北線"],
  metroFukutoshin: ["Fukutoshin Line", "副都心線"],
  toeiAsakusa: ["Asakusa Line", "浅草線"],
  toeiMita: ["Mita Line", "三田線"],
  toeiShinjuku: ["Shinjuku Line", "新宿線"],
  toeiOedo: ["Oedo Line", "Ōedo Line", "大江戸線"],
  tokyuToyoko: ["Toyoko Line", "Tōyoko Line", "東横線"],
  tokyuMeguro: ["Meguro Line", "目黒線"],
  tokyuDenEnToshi: ["Den-en-toshi Line", "Den-en-toshi", "田園都市線"],
  keikyuMain: ["Keikyu Main Line", "Keikyū Main Line", "京急本線"],
  minatomirai: ["Minatomirai Line", "みなとみらい線"],
  sotetsuMain: ["Sotetsu Main Line", "Sōtetsu Main Line", "相鉄本線"],
  yokohamaBlue: ["Blue Line", "ブルーライン"],
};

/** First station of `line` mentioned in the text (Japanese or English), canonical English name. */
export function extractPlace(text: string, line?: LineId): string | null {
  const lines = line ? [line] : (Object.keys(STATIONS) as LineId[]);
  let best: { name: string; at: number } | null = null;
  for (const l of lines) {
    for (const [en, ja] of STATIONS[l] ?? []) {
      for (const needle of [ja, en]) {
        const at = needle === en ? text.toLowerCase().indexOf(en.toLowerCase()) : text.indexOf(ja);
        if (at >= 0 && (!best || at < best.at || (at === best.at && en.length > best.name.length))) best = { name: en, at };
      }
    }
  }
  return best?.name ?? null;
}
