/**
 * Tokaido + Sanyo Shinkansen stations, Tokyo -> Hakata.
 *
 * `km` is the fare-calculation operating km (営業キロ) from Tokyo. The Tokaido Shinkansen uses the
 * Tokaido main line's km (Tokyo-Shin-Osaka 552.6, although the high-speed track is 515.4 km), and
 * the Sanyo Shinkansen uses the Sanyo main line's km (Shin-Osaka-Hakata 622.3).
 * Source: JR Central / JR West route tables as reproduced in
 *   https://ja.wikipedia.org/wiki/東海道新幹線 (駅一覧, 営業キロ) and
 *   https://ja.wikipedia.org/wiki/山陽新幹線 (駅一覧, 営業キロ).
 * Cross-check: these km give exactly the published base fares Tokyo-Kyoto 8,360 / Tokyo-Shin-Osaka
 * 8,910 / Tokyo-Hakata 14,080 yen (see fares.js), so the km and fare table agree.
 *
 * `stops[type]` = trains of that type MAY stop here (each train has its own stop pattern, a subset).
 * Based on the JR Central / JR West 2026 timetables (departure boards, e.g. https://ekitan.com/transit/shinkansen/section/sf-2590/st-5198):
 * Nozomi: Shinagawa, Shin-Yokohama, Nagoya, Kyoto, Shin-Osaka; on Sanyo Shin-Kobe, Okayama,
 * Hiroshima, Kokura, Hakata plus selected Himeji/Fukuyama/Tokuyama/Shin-Yamaguchi stops.
 * Mizuho/Sakura (Kyushu through trains) run only Shin-Osaka <-> Hakata (and on to Kagoshima-Chuo).
 *
 * `exits[name].car` = car number (16-car train, car 1 at the Hakata/west end, car 16 at the Tokyo end)
 * whose doors land nearest that exit or transfer. MODEL: approximated from station platform maps,
 * good to +-1 car; do not use for anything safety-relevant.
 */

/** @typedef {'nozomi'|'hikari'|'kodama'|'mizuho'|'sakura'} TrainType */
/**
 * @typedef {{ id: string, en: string, ja: string, kana: string, km: number, line: 'tokaido'|'sanyo',
 *   stops: Record<TrainType, boolean>, exits?: Record<string, { car: number, note: string }>,
 *   aliases?: string[] }} Station
 */

/** @param {string} s */
const S = (s) => {
  const set = new Set(s.split(' ').filter(Boolean));
  return { nozomi: set.has('N'), hikari: set.has('H'), kodama: set.has('K'), mizuho: set.has('M'), sakura: set.has('S') };
};

/** @type {Station[]} */
export const STATIONS = [
  { id: 'tokyo', en: 'Tokyo', ja: '東京', kana: 'とうきょう', km: 0, line: 'tokaido', stops: S('N H K'),
    exits: {
      'Yaesu Central / JR transfer': { car: 9, note: 'central stairs to Yaesu Central gate and the JR lines (model)' },
      'Nihonbashi exit': { car: 15, note: 'north end, Tozai line and Nihonbashi (model)' },
      'Marunouchi side': { car: 6, note: 'south stairs, Marunouchi/Keiyo transfer (model)' },
    } },
  { id: 'shinagawa', en: 'Shinagawa', ja: '品川', kana: 'しながわ', km: 6.8, line: 'tokaido', stops: S('N H K'),
    exits: { 'JR transfer / Takanawa exit': { car: 9, note: 'transfer gate to Yamanote and Keikyu (model)' } } },
  { id: 'shin-yokohama', en: 'Shin-Yokohama', ja: '新横浜', kana: 'しんよこはま', km: 28.8, line: 'tokaido', stops: S('N H K'),
    exits: { 'Yokohama Line / subway': { car: 10, note: 'stairs to the JR Yokohama Line and Blue Line (model)' } } },
  { id: 'odawara', en: 'Odawara', ja: '小田原', kana: 'おだわら', km: 83.9, line: 'tokaido', stops: S('H K'),
    exits: { 'Hakone Tozan / Odakyu': { car: 8, note: 'transfer to Hakone (model)' } } },
  { id: 'atami', en: 'Atami', ja: '熱海', kana: 'あたみ', km: 104.6, line: 'tokaido', stops: S('K') },
  { id: 'mishima', en: 'Mishima', ja: '三島', kana: 'みしま', km: 120.7, line: 'tokaido', stops: S('H K') },
  { id: 'shin-fuji', en: 'Shin-Fuji', ja: '新富士', kana: 'しんふじ', km: 146.2, line: 'tokaido', stops: S('K') },
  { id: 'shizuoka', en: 'Shizuoka', ja: '静岡', kana: 'しずおか', km: 180.2, line: 'tokaido', stops: S('H K') },
  { id: 'kakegawa', en: 'Kakegawa', ja: '掛川', kana: 'かけがわ', km: 229.3, line: 'tokaido', stops: S('K') },
  { id: 'hamamatsu', en: 'Hamamatsu', ja: '浜松', kana: 'はままつ', km: 257.1, line: 'tokaido', stops: S('H K') },
  { id: 'toyohashi', en: 'Toyohashi', ja: '豊橋', kana: 'とよはし', km: 293.6, line: 'tokaido', stops: S('H K') },
  { id: 'mikawa-anjo', en: 'Mikawa-Anjo', ja: '三河安城', kana: 'みかわあんじょう', km: 336.3, line: 'tokaido', stops: S('K') },
  { id: 'nagoya', en: 'Nagoya', ja: '名古屋', kana: 'なごや', km: 366.0, line: 'tokaido', stops: S('N H K'),
    exits: { 'Sakura-dori / subway': { car: 13, note: 'east side, Higashiyama/Sakura-dori lines (model)' },
             'Taiko-dori': { car: 8, note: 'Shinkansen gate, Kintetsu/Meitetsu via central concourse (model)' } } },
  { id: 'gifu-hashima', en: 'Gifu-Hashima', ja: '岐阜羽島', kana: 'ぎふはしま', km: 396.3, line: 'tokaido', stops: S('H K') },
  { id: 'maibara', en: 'Maibara', ja: '米原', kana: 'まいばら', km: 445.9, line: 'tokaido', stops: S('H K') },
  { id: 'kyoto', en: 'Kyoto', ja: '京都', kana: 'きょうと', km: 513.6, line: 'tokaido', stops: S('N H K'),
    exits: {
      'Hachijo East / subway': { car: 13, note: 'east stairs: Hachijo east gate, Karasuma subway, taxis south (model)' },
      'Central transfer (JR Nara/Sagano)': { car: 8, note: 'in-station transfer gate to JR lines (model)' },
    } },
  { id: 'shin-osaka', en: 'Shin-Osaka', ja: '新大阪', kana: 'しんおおさか', km: 552.6, line: 'tokaido', stops: S('N H K M S'),
    exits: { 'Midosuji subway / JR': { car: 9, note: 'central concourse to Midosuji line (model)' } } },
  // San'yo Shinkansen (JR West). km = 552.6 + Sanyo operating km from Shin-Osaka.
  { id: 'shin-kobe', en: 'Shin-Kobe', ja: '新神戸', kana: 'しんこうべ', km: 589.5, line: 'sanyo', stops: S('N H K M S'),
    exits: { 'Subway Seishin-Yamate': { car: 8, note: 'single concourse (model)' } } },
  { id: 'nishi-akashi', en: 'Nishi-Akashi', ja: '西明石', kana: 'にしあかし', km: 612.3, line: 'sanyo', stops: S('H K') },
  { id: 'himeji', en: 'Himeji', ja: '姫路', kana: 'ひめじ', km: 644.3, line: 'sanyo', stops: S('N H K S'),
    exits: { 'North exit (castle)': { car: 6, note: 'castle side (model)' } } },
  { id: 'aioi', en: 'Aioi', ja: '相生', kana: 'あいおい', km: 665.0, line: 'sanyo', stops: S('H K') },
  { id: 'okayama', en: 'Okayama', ja: '岡山', kana: 'おかやま', km: 732.9, line: 'sanyo', stops: S('N H K M S'),
    exits: { 'Central / Seto-Ohashi transfer': { car: 9, note: 'transfer to Marine Liner / Shikoku (model)' } } },
  { id: 'shin-kurashiki', en: 'Shin-Kurashiki', ja: '新倉敷', kana: 'しんくらしき', km: 758.6, line: 'sanyo', stops: S('H K') },
  { id: 'fukuyama', en: 'Fukuyama', ja: '福山', kana: 'ふくやま', km: 791.2, line: 'sanyo', stops: S('N H K S') },
  { id: 'shin-onomichi', en: 'Shin-Onomichi', ja: '新尾道', kana: 'しんおのみち', km: 811.3, line: 'sanyo', stops: S('K') },
  { id: 'mihara', en: 'Mihara', ja: '三原', kana: 'みはら', km: 822.8, line: 'sanyo', stops: S('H K') },
  { id: 'higashi-hiroshima', en: 'Higashi-Hiroshima', ja: '東広島', kana: 'ひがしひろしま', km: 862.4, line: 'sanyo', stops: S('K') },
  { id: 'hiroshima', en: 'Hiroshima', ja: '広島', kana: 'ひろしま', km: 894.2, line: 'sanyo', stops: S('N H K M S'),
    exits: { 'South exit (tram)': { car: 5, note: 'trams to Peace Park and Miyajima-guchi (model)' },
             'North exit (Shinkansen)': { car: 10, note: 'buses, hotels (model)' } } },
  { id: 'shin-iwakuni', en: 'Shin-Iwakuni', ja: '新岩国', kana: 'しんいわくに', km: 936.2, line: 'sanyo', stops: S('K') },
  { id: 'tokuyama', en: 'Tokuyama', ja: '徳山', kana: 'とくやま', km: 982.7, line: 'sanyo', stops: S('N H K S') },
  { id: 'shin-yamaguchi', en: 'Shin-Yamaguchi', ja: '新山口', kana: 'しんやまぐち', km: 1027.0, line: 'sanyo', stops: S('N H K S') },
  { id: 'asa', en: 'Asa', ja: '厚狭', kana: 'あさ', km: 1062.1, line: 'sanyo', stops: S('K') },
  { id: 'shin-shimonoseki', en: 'Shin-Shimonoseki', ja: '新下関', kana: 'しんしものせき', km: 1088.7, line: 'sanyo', stops: S('H K') },
  { id: 'kokura', en: 'Kokura', ja: '小倉', kana: 'こくら', km: 1108.0, line: 'sanyo', stops: S('N H K M S') },
  { id: 'hakata', en: 'Hakata', ja: '博多', kana: 'はかた', km: 1174.9, line: 'sanyo', stops: S('N H K M S'),
    exits: { 'Hakata exit / subway': { car: 8, note: 'Kuko (airport) subway line (model)' } } },
];

/** City names people type that mean a Shinkansen station with a different name. */
const ALIASES = {
  'shin-osaka': ['osaka', '大阪', 'おおさか', 'umeda'],
  'shin-kobe': ['kobe', '神戸', 'こうべ'],
  'shin-yokohama': ['新横浜駅'],
  hakata: ['fukuoka', '福岡', 'ふくおか'],
  'shin-fuji': ['fuji'],
  'shin-kurashiki': ['kurashiki', '倉敷'],
  'shin-iwakuni': ['iwakuni', '岩国'],
  'shin-yamaguchi': ['yamaguchi', '山口'],
  'shin-shimonoseki': ['shimonoseki', '下関'],
  'shin-onomichi': ['onomichi', '尾道'],
  kokura: ['kitakyushu', '北九州'],
  tokyo: ['tokyo station', '東京駅'],
};

const BY_ID = new Map(STATIONS.map((s, i) => [s.id, { s, i }]));

/**
 * Normalise romaji/kana/kanji for lookup: lower case, strip macrons, long vowels, 駅, spaces, hyphens.
 * "Kyōto", "kyouto", "Kyoto-eki", "京都駅" -> comparable keys.
 * @param {string} q
 */
export function normalizeName(q) {
  return String(q)
    .normalize('NFKD')
    .replace(/[\u0300-\u036f]/g, '') // macrons and other combining marks
    .toLowerCase()
    .replace(/(station|eki|駅)$/u, '')
    .replace(/[\s\-_'’.・]/g, '')
    .replace(/ou/g, 'o')
    .replace(/oo/g, 'o')
    .replace(/oh(?=[^aeiou]|$)/g, 'o')
    .replace(/uu/g, 'u')
    .trim();
}

/**
 * Levenshtein distance, capped (returns cap+1 once exceeded).
 * @param {string} a
 * @param {string} b
 * @param {number} cap
 */
export function editDistance(a, b, cap = 2) {
  if (Math.abs(a.length - b.length) > cap) return cap + 1;
  let prev = Array.from({ length: b.length + 1 }, (_, j) => j);
  for (let i = 1; i <= a.length; i++) {
    const cur = [i];
    let best = i;
    for (let j = 1; j <= b.length; j++) {
      cur[j] = Math.min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (a[i - 1] === b[j - 1] ? 0 : 1));
      best = Math.min(best, cur[j]);
    }
    if (best > cap) return cap + 1;
    prev = cur;
  }
  return prev[b.length];
}

/** @param {Station} s */
function keysOf(s) {
  return [s.id, s.en, s.ja, s.kana, ...(ALIASES[s.id] || [])].map(normalizeName);
}
const KEYS = STATIONS.map((s) => ({ s, keys: keysOf(s) }));

/**
 * Find a station by English (with or without macrons), kanji, kana, id or common city alias.
 * Allows one typo for names of 5+ characters.
 * @param {string} query
 * @returns {Station|null}
 */
export function findStation(query) {
  if (!query) return null;
  const q = normalizeName(query);
  if (!q) return null;
  for (const { s, keys } of KEYS) if (keys.includes(q)) return s;
  if (q.length >= 5) {
    let best = null;
    let bestD = 2;
    for (const { s, keys } of KEYS) {
      for (const k of keys) {
        const d = editDistance(q, k, 1);
        if (d < bestD) { best = s; bestD = d; }
      }
    }
    if (best) return best;
  }
  return null;
}

/**
 * @param {string} id
 * @returns {Station}
 */
export function stationById(id) {
  const hit = BY_ID.get(id);
  if (!hit) throw new Error(`Unknown station id: ${id}`);
  return hit.s;
}

/** Index along the line (Tokyo = 0). @param {string} id */
export function stationIndex(id) {
  const hit = BY_ID.get(id);
  if (!hit) throw new Error(`Unknown station id: ${id}`);
  return hit.i;
}

/**
 * 'down' = away from Tokyo (westbound, odd train numbers); 'up' = towards Tokyo.
 * @param {string} fromId
 * @param {string} toId
 * @returns {'down'|'up'}
 */
export function direction(fromId, toId) {
  return stationIndex(toId) > stationIndex(fromId) ? 'down' : 'up';
}

/**
 * Station ids strictly between a and b, in travel order.
 * @param {string} fromId
 * @param {string} toId
 */
export function stationsBetween(fromId, toId) {
  const a = stationIndex(fromId);
  const b = stationIndex(toId);
  const ids = a < b ? STATIONS.slice(a + 1, b) : STATIONS.slice(b + 1, a).reverse();
  return ids.map((s) => s.id);
}

/** Primary exit (first listed) of a station, or null. @param {string} id */
export function primaryExit(id) {
  const ex = stationById(id).exits;
  if (!ex) return null;
  const [name, v] = Object.entries(ex)[0];
  return { name, ...v };
}
