/**
 * First-mile homes and last-mile points of interest.
 *
 * `minutes` = door-to-platform (homes) or platform-to-door (POIs), including walking inside the
 * Shinkansen station, the local ride and the transfer. MODEL: typical off-peak door-to-door times
 * built from the published local-line running times (JR East / Tokyo Metro / Kyoto City Bus / JR West
 * timetables) plus 6-10 min for walking and transfers. Treat as +-5 min.
 * `alt` (optional, additive to CONTRACT) = minutes to other Shinkansen stations the place is also near,
 * so the planner can board at Shinagawa or Shin-Yokohama when that is quicker.
 */
import { normalizeName, editDistance } from './stations.js';

/**
 * @typedef {{ id: string, en: string, ja: string, kind: 'home'|'poi', stationId: string, minutes: number,
 *   via: string, note?: string, alt?: Record<string, number> }} Place
 */

/** @type {Place[]} */
export const PLACES = [
  // --- Homes (first mile, Tokyo area) ---
  { id: 'shibuya', en: 'Shibuya', ja: '渋谷', kind: 'home', stationId: 'tokyo', minutes: 25, via: 'JR Yamanote Line (or Ginza Line) to Tokyo', alt: { shinagawa: 20 } },
  { id: 'shinjuku', en: 'Shinjuku', ja: '新宿', kind: 'home', stationId: 'tokyo', minutes: 22, via: 'JR Chuo Rapid to Tokyo', alt: { shinagawa: 28 } },
  { id: 'ikebukuro', en: 'Ikebukuro', ja: '池袋', kind: 'home', stationId: 'tokyo', minutes: 27, via: 'Marunouchi Line to Tokyo', alt: { shinagawa: 35 } },
  { id: 'kichijoji', en: 'Kichijoji', ja: '吉祥寺', kind: 'home', stationId: 'tokyo', minutes: 40, via: 'JR Chuo Rapid to Tokyo' },
  { id: 'ueno', en: 'Ueno', ja: '上野', kind: 'home', stationId: 'tokyo', minutes: 15, via: 'JR Yamanote / Keihin-Tohoku to Tokyo' },
  { id: 'omiya', en: 'Omiya', ja: '大宮', kind: 'home', stationId: 'tokyo', minutes: 42, via: 'JR Ueno-Tokyo Line to Tokyo', alt: { shinagawa: 52 } },
  { id: 'roppongi', en: 'Roppongi', ja: '六本木', kind: 'home', stationId: 'shinagawa', minutes: 30, via: 'Taxi / Namboku Line + Yamanote to Shinagawa', alt: { tokyo: 28 } },
  { id: 'kawasaki', en: 'Kawasaki', ja: '川崎', kind: 'home', stationId: 'shinagawa', minutes: 20, via: 'JR Tokaido / Keihin-Tohoku to Shinagawa', alt: { 'shin-yokohama': 30 } },
  { id: 'yokohama', en: 'Yokohama', ja: '横浜', kind: 'home', stationId: 'shin-yokohama', minutes: 22, via: 'JR Yokohama Line (or Blue Line) to Shin-Yokohama' },
  { id: 'musashi-kosugi', en: 'Musashi-Kosugi', ja: '武蔵小杉', kind: 'home', stationId: 'shin-yokohama', minutes: 22, via: 'Tokyu Shin-Yokohama Line', alt: { shinagawa: 22 } },
  { id: 'umeda', en: 'Umeda (Osaka)', ja: '梅田', kind: 'home', stationId: 'shin-osaka', minutes: 15, via: 'JR Kyoto Line / Midosuji Line to Shin-Osaka' },
  // --- POIs (last mile) ---
  { id: 'fushimi-inari', en: 'Fushimi Inari Taisha', ja: '伏見稲荷大社', kind: 'poi', stationId: 'kyoto', minutes: 18, via: 'JR Nara Line 5 min to Inari + walk' },
  { id: 'kiyomizu-dera', en: 'Kiyomizu-dera', ja: '清水寺', kind: 'poi', stationId: 'kyoto', minutes: 30, via: 'Taxi (or City Bus 206) + uphill walk', note: 'Bus queues on weekends can add 15 min' },
  { id: 'kinkaku-ji', en: 'Kinkaku-ji', ja: '金閣寺', kind: 'poi', stationId: 'kyoto', minutes: 40, via: 'City Bus 205 or taxi' },
  { id: 'arashiyama', en: 'Arashiyama', ja: '嵐山', kind: 'poi', stationId: 'kyoto', minutes: 30, via: 'JR Sagano Line to Saga-Arashiyama + walk' },
  { id: 'gion', en: 'Gion', ja: '祇園', kind: 'poi', stationId: 'kyoto', minutes: 22, via: 'Taxi, or Karasuma + Tozai subway' },
  { id: 'dotonbori', en: 'Dotonbori', ja: '道頓堀', kind: 'poi', stationId: 'shin-osaka', minutes: 25, via: 'Midosuji Line to Namba + walk' },
  { id: 'usj', en: 'Universal Studios Japan', ja: 'ユニバーサル・スタジオ・ジャパン', kind: 'poi', stationId: 'shin-osaka', minutes: 35, via: 'JR Kyoto Line + Yumesaki Line via Nishikujo' },
  { id: 'osaka-castle', en: 'Osaka Castle', ja: '大阪城', kind: 'poi', stationId: 'shin-osaka', minutes: 30, via: 'Midosuji + Chuo Line to Tanimachi 4-chome' },
  { id: 'peace-park', en: 'Hiroshima Peace Memorial Park', ja: '平和記念公園', kind: 'poi', stationId: 'hiroshima', minutes: 28, via: 'Hiroden tram 2/6 to Genbaku Dome-mae' },
  { id: 'miyajima', en: 'Miyajima (Itsukushima Shrine)', ja: '宮島', kind: 'poi', stationId: 'hiroshima', minutes: 65, via: 'JR Sanyo Line to Miyajimaguchi + JR ferry' },
  { id: 'nagoya-castle', en: 'Nagoya Castle', ja: '名古屋城', kind: 'poi', stationId: 'nagoya', minutes: 25, via: 'Meijo Line to Nagoyajo' },
  { id: 'harborland', en: 'Kobe Harborland', ja: '神戸ハーバーランド', kind: 'poi', stationId: 'shin-kobe', minutes: 22, via: 'Seishin-Yamate subway + Kaigan Line' },
  { id: 'canal-city', en: 'Canal City Hakata', ja: 'キャナルシティ博多', kind: 'poi', stationId: 'hakata', minutes: 18, via: 'Walk / bus' },
  { id: 'dazaifu', en: 'Dazaifu Tenmangu', ja: '太宰府天満宮', kind: 'poi', stationId: 'hakata', minutes: 50, via: 'Nishitetsu Tabito bus' },
  { id: 'hakone-yumoto', en: 'Hakone-Yumoto', ja: '箱根湯本', kind: 'poi', stationId: 'odawara', minutes: 25, via: 'Hakone Tozan / Odakyu to Hakone-Yumoto' },
  { id: 'okayama-korakuen', en: 'Okayama Korakuen', ja: '岡山後楽園', kind: 'poi', stationId: 'okayama', minutes: 20, via: 'Tram to Shiroshita + walk' },
  { id: 'himeji-castle', en: 'Himeji Castle', ja: '姫路城', kind: 'poi', stationId: 'himeji', minutes: 20, via: 'Walk up Otemae-dori' },
];

const KEYS = PLACES.map((p) => ({ p, keys: [p.id, p.en, p.ja, p.en.split(' (')[0], p.en.split(' ')[0]].map(normalizeName) }));

/**
 * @param {string} id
 * @returns {Place|null}
 */
export function placeById(id) {
  return PLACES.find((p) => p.id === id) || null;
}

/**
 * Find a place by id, English or Japanese name (prefix match on the first word, one typo allowed).
 * @param {string} query
 * @returns {Place|null}
 */
export function findPlace(query) {
  if (!query) return null;
  const q = normalizeName(query);
  if (!q) return null;
  for (const { p, keys } of KEYS) if (keys.includes(q)) return p;
  for (const { p, keys } of KEYS) if (q.length >= 4 && keys.some((k) => k.startsWith(q) || (k.length >= 4 && q.startsWith(k)))) return p;
  if (q.length >= 5) for (const { p, keys } of KEYS) if (keys.some((k) => editDistance(q, k, 1) <= 1)) return p;
  return null;
}

/**
 * Minutes from a home to a given Shinkansen station (null if the place is not near that station).
 * @param {Place} place
 * @param {string} stationId
 */
export function minutesToStation(place, stationId) {
  if (place.stationId === stationId) return place.minutes;
  return place.alt?.[stationId] ?? null;
}
