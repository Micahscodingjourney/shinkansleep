import type { ShinkansenLineId as LineId } from "../types.js";

/** Stations along each line (en, ja). Used for place extraction from operator texts. */
export const STATIONS: Record<LineId, [string, string][]> = {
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
};

/** First station of `line` mentioned in the text (Japanese or English), canonical English name. */
export function extractPlace(text: string, line?: LineId): string | null {
  const lines = line ? [line] : (Object.keys(STATIONS) as LineId[]);
  let best: { name: string; at: number } | null = null;
  for (const l of lines) {
    for (const [en, ja] of STATIONS[l]) {
      for (const needle of [ja, en]) {
        const at = needle === en ? text.toLowerCase().indexOf(en.toLowerCase()) : text.indexOf(ja);
        if (at >= 0 && (!best || at < best.at || (at === best.at && en.length > best.name.length))) best = { name: en, at };
      }
    }
  }
  return best?.name ?? null;
}
