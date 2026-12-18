import { WEATHER_LOCATIONS, type WeatherLocation } from "../weather/openMeteo.js";
import { isShinkansenLine, type LineId, LINES } from "../types.js";

/**
 * Where each of the 49 lines runs: the JMA forecast offices (prefectures) it crosses, for warnings
 * (jma.ts) and quakes (quake.ts), and the weather points used for its gust/rain/snow forecast.
 */

/** A JMA forecast office ("offices" level of https://www.jma.go.jp/bosai/common/const/area.json). */
export interface Prefecture {
  /** JMA office code: the `<areaCode>` of bosai/warning/data/warning/<areaCode>.json. */
  code: string;
  en: string;
  ja: string;
  /** Prefecture name as P2P地震情報 writes it in `points[].pref`. */
  quakePref: string;
}

export const PREFECTURES: Record<string, Prefecture> = {
  "017000": { code: "017000", en: "Oshima/Hiyama (Hokkaido)", ja: "渡島・檜山地方", quakePref: "北海道" },
  "020000": { code: "020000", en: "Aomori", ja: "青森県", quakePref: "青森県" },
  "030000": { code: "030000", en: "Iwate", ja: "岩手県", quakePref: "岩手県" },
  "040000": { code: "040000", en: "Miyagi", ja: "宮城県", quakePref: "宮城県" },
  "050000": { code: "050000", en: "Akita", ja: "秋田県", quakePref: "秋田県" },
  "060000": { code: "060000", en: "Yamagata", ja: "山形県", quakePref: "山形県" },
  "070000": { code: "070000", en: "Fukushima", ja: "福島県", quakePref: "福島県" },
  "080000": { code: "080000", en: "Ibaraki", ja: "茨城県", quakePref: "茨城県" },
  "090000": { code: "090000", en: "Tochigi", ja: "栃木県", quakePref: "栃木県" },
  "100000": { code: "100000", en: "Gunma", ja: "群馬県", quakePref: "群馬県" },
  "110000": { code: "110000", en: "Saitama", ja: "埼玉県", quakePref: "埼玉県" },
  "120000": { code: "120000", en: "Chiba", ja: "千葉県", quakePref: "千葉県" },
  "130000": { code: "130000", en: "Tokyo", ja: "東京都", quakePref: "東京都" },
  "140000": { code: "140000", en: "Kanagawa", ja: "神奈川県", quakePref: "神奈川県" },
  "150000": { code: "150000", en: "Niigata", ja: "新潟県", quakePref: "新潟県" },
  "160000": { code: "160000", en: "Toyama", ja: "富山県", quakePref: "富山県" },
  "170000": { code: "170000", en: "Ishikawa", ja: "石川県", quakePref: "石川県" },
  "180000": { code: "180000", en: "Fukui", ja: "福井県", quakePref: "福井県" },
  "200000": { code: "200000", en: "Nagano", ja: "長野県", quakePref: "長野県" },
  "210000": { code: "210000", en: "Gifu", ja: "岐阜県", quakePref: "岐阜県" },
  "220000": { code: "220000", en: "Shizuoka", ja: "静岡県", quakePref: "静岡県" },
  "230000": { code: "230000", en: "Aichi", ja: "愛知県", quakePref: "愛知県" },
  "250000": { code: "250000", en: "Shiga", ja: "滋賀県", quakePref: "滋賀県" },
  "260000": { code: "260000", en: "Kyoto", ja: "京都府", quakePref: "京都府" },
  "270000": { code: "270000", en: "Osaka", ja: "大阪府", quakePref: "大阪府" },
  "280000": { code: "280000", en: "Hyogo", ja: "兵庫県", quakePref: "兵庫県" },
  "330000": { code: "330000", en: "Okayama", ja: "岡山県", quakePref: "岡山県" },
  "340000": { code: "340000", en: "Hiroshima", ja: "広島県", quakePref: "広島県" },
  "350000": { code: "350000", en: "Yamaguchi", ja: "山口県", quakePref: "山口県" },
  "400000": { code: "400000", en: "Fukuoka", ja: "福岡県", quakePref: "福岡県" },
  "410000": { code: "410000", en: "Saga", ja: "佐賀県", quakePref: "佐賀県" },
  "420000": { code: "420000", en: "Nagasaki", ja: "長崎県", quakePref: "長崎県" },
  "430000": { code: "430000", en: "Kumamoto", ja: "熊本県", quakePref: "熊本県" },
  // Kagoshima without the Amami islands (those are office 460040).
  "460100": { code: "460100", en: "Kagoshima", ja: "鹿児島県", quakePref: "鹿児島県" },
};

const TOKYO = "130000";
const KANAGAWA = "140000";
const CHIBA = "120000";
const SAITAMA = "110000";
const IBARAKI = "080000";
const TOCHIGI = "090000";
const GUNMA = "100000";
const TOHOKU_SOUTH = [TOKYO, SAITAMA, TOCHIGI, "070000"];

/** Prefectures each line crosses (route maps of the operators). */
export const LINE_PREFECTURES: Record<LineId, string[]> = {
  tokaido: [TOKYO, KANAGAWA, "220000", "230000", "210000", "250000", "260000", "270000"],
  sanyo: ["270000", "280000", "330000", "340000", "350000", "400000"],
  kyushu: ["400000", "410000", "430000", "460100"],
  tohoku: [...TOHOKU_SOUTH, "040000", "030000", "020000"],
  yamagata: [...TOHOKU_SOUTH, "060000"],
  akita: [...TOHOKU_SOUTH, "040000", "030000", "050000"],
  joetsu: [TOKYO, SAITAMA, GUNMA, "150000"],
  hokuriku: [TOKYO, SAITAMA, GUNMA, "200000", "150000", "160000", "170000", "180000"],
  hokkaido: ["020000", "017000"],
  nishiKyushu: ["410000", "420000"],
  yamanote: [TOKYO],
  keihinTohoku: [SAITAMA, TOKYO, KANAGAWA],
  saikyo: [TOKYO, SAITAMA],
  shonanShinjuku: [SAITAMA, TOKYO, KANAGAWA],
  uenoTokyo: [SAITAMA, TOKYO, KANAGAWA],
  tokaidoLine: [TOKYO, KANAGAWA, "220000"],
  yokosuka: [TOKYO, KANAGAWA],
  chuoRapid: [TOKYO],
  chuoSobuLocal: [TOKYO, CHIBA],
  sobuRapid: [TOKYO, CHIBA],
  keiyo: [TOKYO, CHIBA],
  musashino: [TOKYO, SAITAMA, CHIBA],
  nambu: [TOKYO, KANAGAWA],
  yokohamaLine: [KANAGAWA, TOKYO],
  jobanRapid: [TOKYO, CHIBA, IBARAKI],
  jobanLocal: [TOKYO, CHIBA, IBARAKI],
  utsunomiya: [TOKYO, SAITAMA, IBARAKI, TOCHIGI],
  takasaki: [TOKYO, SAITAMA, GUNMA],
  tokyoMonorail: [TOKYO],
  metroGinza: [TOKYO],
  metroMarunouchi: [TOKYO],
  metroHibiya: [TOKYO],
  metroTozai: [TOKYO, CHIBA],
  metroChiyoda: [TOKYO],
  metroYurakucho: [TOKYO, SAITAMA],
  metroHanzomon: [TOKYO],
  metroNamboku: [TOKYO],
  metroFukutoshin: [TOKYO, SAITAMA],
  toeiAsakusa: [TOKYO],
  toeiMita: [TOKYO],
  toeiShinjuku: [TOKYO, CHIBA],
  toeiOedo: [TOKYO],
  tokyuToyoko: [TOKYO, KANAGAWA],
  tokyuMeguro: [TOKYO, KANAGAWA],
  tokyuDenEnToshi: [TOKYO, KANAGAWA],
  keikyuMain: [TOKYO, KANAGAWA],
  minatomirai: [KANAGAWA],
  sotetsuMain: [KANAGAWA],
  yokohamaBlue: [KANAGAWA],
};

/** Every office we poll for warnings. */
export const RISK_PREFECTURE_CODES: string[] = [...new Set(LINES.flatMap((l) => LINE_PREFECTURES[l]))].sort();

/**
 * Extra forecast points for the Tokyo-area lines (the Shinkansen use WEATHER_LOCATIONS, the points the
 * recorder logs). Chosen at the exposed spots that usually stop trains in wind: river bridges and the bay.
 */
export const TOKYO_AREA_POINTS: WeatherLocation[] = [
  { key: "bayKeiyo", latitude: 35.637, longitude: 139.879, lines: [] }, // Keiyo Line, Kasai-Rinkai-Kōen / Maihama
  { key: "chiba", latitude: 35.613, longitude: 140.113, lines: [] },
  { key: "arakawaMouth", latitude: 35.668, longitude: 139.857, lines: [] }, // Tozai, Sōbu, Keiyo Arakawa bridges
  { key: "edogawa", latitude: 35.716, longitude: 139.903, lines: [] }, // Edogawa bridges (Sōbu, Toei Shinjuku, Musashino)
  { key: "haneda", latitude: 35.553, longitude: 139.781, lines: [] }, // Monorail, Keikyū airport branch
  { key: "tamagawa", latitude: 35.583, longitude: 139.668, lines: [] }, // Tama river bridges (Tōkyū, Keikyū, Tōkaidō, Yokosuka, Nambu)
  { key: "yokohama", latitude: 35.466, longitude: 139.622, lines: [] },
  { key: "saitama", latitude: 35.906, longitude: 139.624, lines: [] },
  { key: "westTokyo", latitude: 35.698, longitude: 139.414, lines: [] }, // Chūō Rapid, Tachikawa
  { key: "toride", latitude: 35.911, longitude: 140.05, lines: [] }, // Jōban, Tone river bridge
  { key: "tonegawaNorth", latitude: 36.195, longitude: 139.72, lines: [] }, // Utsunomiya / Takasaki Tone bridges
];

const AREA_KEYS: Partial<Record<LineId, string[]>> = {
  yamanote: ["tokyo"],
  keihinTohoku: ["tokyo", "saitama", "tamagawa", "yokohama"],
  saikyo: ["tokyo", "saitama"],
  shonanShinjuku: ["saitama", "tokyo", "tamagawa", "yokohama"],
  uenoTokyo: ["saitama", "tokyo", "tamagawa", "yokohama"],
  tokaidoLine: ["tokyo", "tamagawa", "yokohama"],
  yokosuka: ["tokyo", "tamagawa", "yokohama"],
  chuoRapid: ["tokyo", "westTokyo"],
  chuoSobuLocal: ["tokyo", "westTokyo", "edogawa", "chiba"],
  sobuRapid: ["tokyo", "arakawaMouth", "edogawa", "chiba"],
  keiyo: ["arakawaMouth", "bayKeiyo", "chiba"],
  musashino: ["westTokyo", "saitama", "edogawa", "bayKeiyo"],
  nambu: ["tamagawa", "westTokyo"],
  yokohamaLine: ["yokohama", "westTokyo"],
  jobanRapid: ["tokyo", "toride"],
  jobanLocal: ["tokyo", "toride"],
  utsunomiya: ["tokyo", "saitama", "tonegawaNorth"],
  takasaki: ["tokyo", "saitama", "tonegawaNorth"],
  tokyoMonorail: ["haneda", "tokyo"],
  metroGinza: ["tokyo"],
  metroMarunouchi: ["tokyo"],
  metroHibiya: ["tokyo"],
  metroTozai: ["tokyo", "arakawaMouth"],
  metroChiyoda: ["tokyo"],
  metroYurakucho: ["tokyo", "saitama"],
  metroHanzomon: ["tokyo"],
  metroNamboku: ["tokyo"],
  metroFukutoshin: ["tokyo", "saitama"],
  toeiAsakusa: ["tokyo"],
  toeiMita: ["tokyo"],
  toeiShinjuku: ["tokyo", "edogawa"],
  toeiOedo: ["tokyo"],
  tokyuToyoko: ["tamagawa", "yokohama"],
  tokyuMeguro: ["tokyo", "tamagawa"],
  tokyuDenEnToshi: ["tamagawa", "westTokyo"],
  keikyuMain: ["tamagawa", "haneda", "yokohama"],
  minatomirai: ["yokohama"],
  sotetsuMain: ["yokohama"],
  yokohamaBlue: ["yokohama"],
};

/** All forecast points the risk model asks Open-Meteo for (one request). */
export const RISK_POINTS: WeatherLocation[] = [...WEATHER_LOCATIONS, ...TOKYO_AREA_POINTS];

/** Forecast point keys for a line. */
export function riskPointKeys(line: LineId): string[] {
  if (isShinkansenLine(line)) return WEATHER_LOCATIONS.filter((l) => l.lines.includes(line)).map((l) => l.key);
  return AREA_KEYS[line] ?? ["tokyo"];
}

/**
 * Point keys with logged history (WEATHER_LOCATIONS only), for fitting: the Tokyo-area lines use the
 * logged "tokyo" point, their only one with history.
 */
export function historyPointKeys(line: LineId): string[] {
  const logged = new Set(WEATHER_LOCATIONS.map((l) => l.key));
  const keys = riskPointKeys(line).filter((k) => logged.has(k));
  return keys.length ? keys : ["tokyo"];
}

export function prefecturesOf(line: LineId): Prefecture[] {
  return LINE_PREFECTURES[line].map((c) => PREFECTURES[c]!).filter(Boolean);
}
