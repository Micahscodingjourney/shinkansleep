/**
 * Fares and ticket products for the Tokaido / Sanyo Shinkansen (prices valid Dec 2026; the announced
 * Nozomi/Mizuho reserved-seat increase starts 2027-07-01 and is NOT applied, see notes).
 *
 * Published anchors (regular season, adult, yen), all cross-checked between two sources:
 *   Tokyo-Kyoto      base fare 8,360; express Nozomi reserved 5,810, Hikari/Kodama reserved 5,490,
 *                    non-reserved 4,960, Green (Nozomi) 10,680 -> totals 14,170 / 13,850 / 13,320 / 19,040
 *                    https://ekitan.com/transit/shinkansen/section/sf-2590/st-5198
 *                    https://jr-shinkansen.net/articles/tokyo-kyoto/
 *   Tokyo-Shin-Osaka 14,720 / 14,400 / 13,870, Green 19,590  https://jr-shinkansen.net/articles/tokyo-osaka/
 *   Tokyo -> every station (totals by train type): https://shinkansen.tabiris.com/fare02.html
 *   smartEX / EX予約 / EX早特21 / EX早特7 / EXファミリー早特7 / EX早特3 Green / ぷらっとこだま for
 *   Tokyo-Kyoto: https://jr-shinkansen.net/articles/tokyo-kyoto/ , https://tabiris.com/archives/shinkansen-tokyo-kyoto2026/
 *   and Tokyo-Shin-Osaka: https://jr-shinkansen.net/articles/tokyo-osaka/ , https://tabiris.com/archives/shinkansen-tokyo-osaka2026/
 *   ぷらっとこだま tiers/rules: https://tabiris.com/archives/purakoma
 *   EX早特21 rules: https://smart-ex.jp/product/hayatoku21/ ; EX product change rules: https://smart-ex.jp/product/hayatoku1/
 *   Announced 2027 increase: https://www.kanaloco.jp/news/social/article-1312950.html
 *
 * Every other station pair is DERIVED: base fare from the JR trunk-line fare table by operating km,
 * express fee from distance bands reverse-engineered from the published Tokyo->station totals above
 * (they reproduce all 24 published Tokyo pairs exactly), and EX product prices from the published
 * Tokyo-Kyoto / Tokyo-Shin-Osaka discounts (MODEL; flagged in each quote's notes).
 */
import { stationById, stationIndex } from './stations.js';
import { season, seasonAdjustment } from './calendar.js';
import { addDays, daysBetween, oneMonthBefore, isWeekendOrHoliday, weekday } from './time.js';
import { loadFactor } from './seats.js';
import { unit } from './rng.js';

export { season } from './calendar.js';

/**
 * @typedef {'standard'|'smartex'|'ex-reserve'|'ex-hayatoku-21'|'ex-hayatoku'|'ex-family-hayatoku-7'|'ex-green-hayatoku'|'platt-kodama'} Product
 * @typedef {import('./seats.js').SeatClass} SeatClass
 * @typedef {import('./timetable.js').Train} Train
 * @typedef {{ product: Product, productName: string, seatClass: SeatClass, eligible: boolean, reason?: string,
 *   perAdult: number, perChild: number, total: number, breakdown: { label: string, yen: number }[],
 *   bookBy?: string, changeRule: string, refundRule: string, notes: string[], model: boolean,
 *   source: string }} Quote
 */

const SRC_RULES = 'https://railway.jr-central.co.jp/ticket-rule/'; // JR Central passenger rules (refund/change fees)

/** @type {Record<Product, { name: string, summary: string, requires: string[], changeRule: string, refundRule: string, source: string }>} */
export const PRODUCTS = {
  standard: {
    name: 'Standard ticket',
    summary: 'Base fare + limited express ticket (乗車券+特急券), paper or linked to a transport IC card. Any seat class.',
    requires: [],
    changeRule: 'One free change before the booked train leaves (pay or get back the difference). If you miss the train, ride non-reserved on a later train the same day.',
    refundRule: 'Before departure: 220 yen (base fare) + 340 yen reserved express fee up to 2 days before, 30% of the express fee (min 340) from the day before. Non-reserved: 220 yen each.',
    source: SRC_RULES,
  },
  smartex: {
    name: 'smartEX',
    summary: 'Free JR ticketless membership: book on the phone, tap in with your IC card. Always 200 yen off reserved seats.',
    requires: ['smartEX account (free)', 'credit card', 'transport IC card or QR ticket'],
    changeRule: 'Unlimited free changes on the app until the booked train leaves (pay or get back the difference).',
    refundRule: '320 yen fee before departure.',
    source: 'https://smart-ex.jp/',
  },
  'ex-reserve': {
    name: 'EX予約 (Express Reservation)',
    summary: 'Paid JR membership (1,100 yen/year) with member prices that do not change with the season.',
    requires: ['EX membership (1,100 yen/year)', 'credit card', 'EX-IC or transport IC card'],
    changeRule: 'Unlimited free changes until the booked train leaves.',
    refundRule: '320 yen fee before departure.',
    source: 'https://tabiris.com/archives/shinkansen-tokyo-kyoto2026/',
  },
  'ex-hayatoku-21': {
    name: 'EX早特21 (Hayatoku 21)',
    summary: 'Early-bird Nozomi reserved seat: book 21 days to 1 month ahead, limited seats per train.',
    requires: ['smartEX or EX account', 'book by 23:30, 21 days before', 'Nozomi only (Mizuho/Sakura on Sanyo)'],
    changeRule: 'No changes (seat swap on the same train only). Cancel and rebook instead.',
    refundRule: '320 yen fee before departure. After a 2h+ delay the express part is refunded.',
    source: 'https://smart-ex.jp/product/hayatoku21/',
  },
  'ex-hayatoku': {
    name: 'EX早特7 (Hayatoku 7)',
    summary: 'Hikari/Kodama reserved seat booked at least 7 days ahead (Tokaido section).',
    requires: ['smartEX or EX account', 'book by 23:30, 7 days before', 'Hikari or Kodama only'],
    changeRule: 'Free changes before departure; moving to a train outside the conditions re-prices to another EX product.',
    refundRule: '320 yen fee before departure.',
    source: 'https://smart-ex.jp/product/hayatoku1/',
  },
  'ex-family-hayatoku-7': {
    name: 'EXファミリー早特7 (Family Hayatoku 7)',
    summary: 'Hikari/Kodama reserved seats for 2-6 people on weekends and holidays, 7 days ahead.',
    requires: ['smartEX or EX account', '2-6 travellers', 'Sat/Sun/holiday', 'book 7 days before'],
    changeRule: 'Free changes before departure within the conditions; otherwise re-priced.',
    refundRule: '320 yen per person before departure.',
    source: 'https://tabiris.com/archives/shinkansen-tokyo-kyoto2026/',
  },
  'ex-green-hayatoku': {
    name: 'EX早特3 Green (Green Hayatoku 3)',
    summary: 'Green car on Nozomi, Hikari or Kodama, booked at least 3 days ahead.',
    requires: ['smartEX or EX account', 'book by 23:30, 3 days before', 'Green car'],
    changeRule: 'Free changes before departure; outside the conditions re-priced to another product.',
    refundRule: '320 yen fee before departure.',
    source: 'https://smart-ex.jp/topics/detail/?id=647',
  },
  'platt-kodama': {
    name: 'ぷらっとこだま (Platt Kodama)',
    summary: 'JR Tokai Tours package: Kodama only, cheapest fixed seat, includes one drink coupon.',
    requires: ['JR Tokai Tours online booking (smartEX/EX login)', 'Kodama only', 'book by 23:30 the day before'],
    changeRule: 'No changes to train, date or people (seat swap only). Cancel and rebook.',
    refundRule: 'Free 11+ days before; 20% 10-8 days, 30% 7-2 days, 40% the day before, 50% on the day, 100% after departure.',
    source: 'https://tabiris.com/archives/purakoma',
  },
};

// ---------------------------------------------------------------------------------------------
// Base fare (運賃): JR Honshu trunk-line fare table (幹線, 2019 consumption-tax revision), used by
// JR Central and JR West. Upper km bound -> yen. Reproduces the published Tokyo-Kyoto 8,360,
// Tokyo-Nagoya 6,380, Tokyo-Shin-Osaka 8,910, Tokyo-Hiroshima 11,880, Tokyo-Hakata 14,080.
// Table: https://www.jreast.co.jp/ryokaku/02_hen/03_syo/02_setsu/02.html (pre-2026 JR East
// version of the same national table; JR East's March 2026 revision does not apply to JR Central/West).
const FARE_BANDS = [
  [3, 150], [6, 190], [10, 200], [15, 240], [20, 330], [25, 420], [30, 510], [35, 590], [40, 680],
  [45, 770], [50, 860], [60, 990], [70, 1170], [80, 1340], [90, 1520], [100, 1690], [120, 1980],
  [140, 2310], [160, 2640], [180, 3080], [200, 3410], [220, 3740], [240, 4070], [260, 4510],
  [280, 4840], [300, 5170], [320, 5500], [340, 5720], [360, 6050], [380, 6380], [400, 6600],
  [420, 6930], [440, 7150], [460, 7480], [480, 7700], [500, 8030], [520, 8360], [540, 8580],
  [560, 8910], [580, 9130], [600, 9460], [640, 9790], [680, 10010], [720, 10340], [760, 10670],
  [800, 11000], [840, 11330], [880, 11550], [920, 11880], [960, 12210], [1000, 12540],
  [1040, 12870], [1080, 13200], [1120, 13420], [1160, 13750], [1200, 14080],
];

/**
 * JR base fare by operating km (fractions of a km round up, JR rule).
 * @param {number} km
 */
export function baseFare(km) {
  const k = Math.ceil(km - 1e-9);
  for (const [max, yen] of FARE_BANDS) if (k <= max) return yen;
  return 14080 + Math.ceil((k - 1200) / 40) * 330; // beyond Hakata (not used), MODEL
}

/**
 * Fare-calculation km between two stations. Shinagawa counts as Tokyo for trips over 100 km
 * (東京山手線内 / 東京都区内 rule, which is why JR quotes "Tokyo/Shinagawa" at one price).
 * @param {string} fromId @param {string} toId
 */
export function fareKm(fromId, toId) {
  let a = stationById(fromId).km;
  let b = stationById(toId).km;
  const d = Math.abs(a - b);
  if (d > 100) {
    if (fromId === 'shinagawa') a = 0;
    if (toId === 'shinagawa') b = 0;
  }
  return Math.round(Math.abs(a - b) * 10) / 10;
}

// Hikari/Kodama reserved express fee (regular season) by km band. Derived from the 24 published
// Tokyo->station totals (https://shinkansen.tabiris.com/fare02.html) minus the base fare, plus the
// Kyoto-origin table https://shinkansen.tabiris.com/fare16.html ; every published pair matches.
const EXPRESS_BANDS = [
  [140, 2290], [200, 3060], [300, 3930], [400, 4710], [500, 5150], [600, 5490], [700, 5920],
  [800, 6460], [900, 7030], [1000, 7570], [1100, 8130], [1200, 8670],
];
// Green fee (グリーン料金) by km, JR Central/West Shinkansen. 401-600 km = 5,400 reproduces the
// published Tokyo-Kyoto Green 19,040 = 8,360 + (5,490 - 530) + 5,400 + 320. Other bands: JR tariff (MODEL check).
const GREEN_BANDS = [[100, 1300], [200, 2800], [400, 4190], [600, 5400], [800, 6600], [Infinity, 7790]];

/** @param {Array<number[]>} bands @param {number} km */
const band = (bands, km) => {
  const k = Math.ceil(km - 1e-9);
  for (const [max, yen] of bands) if (k <= max) return yen;
  return bands[bands.length - 1][1];
};

/** Nozomi/Mizuho supplement (のぞみ加算). Tokaido part + Sanyo part, from the published totals. MODEL fit. */
function fastSupplement(fromId, toId) {
  const so = stationById('shin-osaka').km;
  const a = Math.min(stationById(fromId).km, stationById(toId).km);
  const b = Math.max(stationById(fromId).km, stationById(toId).km);
  const tk = Math.max(0, Math.min(b, so) - a);
  const sk = Math.max(0, b - Math.max(a, so));
  const tPart = tk > 0 ? (tk <= 400 ? 210 : 320) : 0;
  let sPart = 0;
  if (sk > 0 && tPart) sPart = sk <= 50 ? 220 : sk <= 200 ? 320 : sk <= 360 ? 530 : 740;
  // Sanyo-only trips: fitted to Shin-Osaka-Hiroshima 10,950 and Shin-Osaka-Hakata 16,020 (current
  // Nozomi reserved, derived from the 2026-10-16 JR West announcement https://www.traicy.com/posts/20261016385043/
  // in research/fare-anchors.json). MODEL fit, Sanyo express bands themselves are approximated.
  else if (sk > 0) sPart = sk <= 400 ? 190 : 310;
  return tPart + sPart;
}

/** Adjacent stops of all-stations trains pay the special 870 yen non-reserved express fee (特定特急料金). */
function isShortHop(fromId, toId) {
  const ids = new Set([fromId, toId]);
  if (ids.has('shin-yokohama') && (ids.has('tokyo') || ids.has('shinagawa'))) return true;
  return Math.abs(stationIndex(fromId) - stationIndex(toId)) === 1;
}

/**
 * Limited express fee (特急料金) for one adult.
 * @param {string} fromId @param {string} toId
 * @param {import('./stations.js').TrainType} trainType
 * @param {SeatClass} seatClass
 * @param {import('./calendar.js').Season} [s] season (reserved seats only)
 */
export function expressFee(fromId, toId, trainType, seatClass, s = 'regular') {
  const km = expressKm(fromId, toId);
  const reservedHikari = band(EXPRESS_BANDS, km);
  const fast = trainType === 'nozomi' || trainType === 'mizuho' ? fastSupplement(fromId, toId) : 0;
  if (seatClass === 'nonreserved') return isShortHop(fromId, toId) ? 870 : reservedHikari - 530;
  if (seatClass === 'green' || seatClass === 'gran') return reservedHikari - 530 + band(GREEN_BANDS, km) + fast;
  return reservedHikari + fast + seasonAdjustment(s);
}

/** Express fees treat Tokyo and Shinagawa as one zone (published "東京・品川" tables). */
function expressKm(fromId, toId) {
  const k = (id) => (id === 'shinagawa' ? 0 : stationById(id).km);
  if ((fromId === 'shinagawa' && toId === 'tokyo') || (fromId === 'tokyo' && toId === 'shinagawa')) return 6.8;
  return Math.abs(k(fromId) - k(toId));
}

const floor10 = (/** @type {number} */ y) => Math.floor(y / 10) * 10;
const round10 = (/** @type {number} */ y) => Math.round(y / 10) * 10;

// Exact published EX / package prices (adult, regular season). Tokyo and Shinagawa share prices.
// Sources in the file header. B-tier Platt Kodama for Kyoto is interpolated (MODEL).
/** @type {Record<string, any>} */
const ANCHORS = {
  'tokyo|kyoto': {
    smartex: { nozomi: 13970, hikari: 13650, nonreserved: 13320 },
    exReserve: { nozomi: 13680, hikari: 13360, nonreserved: 13070 },
    hayatoku21: 12430, hayatoku7: 11940, family7: 11450,
    greenHayatoku: { nozomi: 16010, hikari: 14120, kodama: 13320 },
    platt: { A: 10960, B: 11040, C: 11470, D: 12660 }, plattGreen: { A: 12220, B: 12300, C: 12690, D: 13960 },
  },
  'tokyo|shin-osaka': {
    smartex: { nozomi: 14520, hikari: 14200, nonreserved: 13870 },
    exReserve: { nozomi: 14230, hikari: 13910, nonreserved: 13620 },
    hayatoku21: 12980, hayatoku7: 12490, family7: 12000,
    greenHayatoku: { nozomi: 16560, hikari: 14670, kodama: 13870 },
    platt: { A: 11360, C: 11900, D: 13130 }, plattGreen: { A: 12550, C: 13040, D: 14350 },
  },
  'tokyo|nagoya': { platt: { A: 9000, D: 10610 }, plattGreen: { A: 9840, D: 11270 } },
  // https://jr-shinkansen.net/articles/tokyo-hiroshima/ (via research/fare-anchors.json)
  'tokyo|hiroshima': {
    smartex: { nozomi: 19560 }, exReserve: { nozomi: 19180 }, hayatoku21: 15390, hayatoku7Nozomi: 16380,
  },
  // https://jr-shinkansen.net/articles/tokyo-hakata (via research/fare-anchors.json)
  'tokyo|hakata': {
    smartex: { nozomi: 23610 }, exReserve: { nozomi: 23160 }, hayatoku21: 17920, hayatoku7Nozomi: 18620,
    greenHayatoku: { nozomi: 24320 }, supreme: 63620,
  },
  // https://www.westjr.co.jp/press/article/2026/10/16/items/261016_00_press_exyoyaku.pdf
  'shin-osaka|hakata': { exReserve: { nozomi: 15640 } },
};
// Supreme Class single cabin (car 10) "from" prices: Tokyo-Kyoto 41,230 (https://jr-shinkansen.net/articles/tokyo-kyoto/),
// Tokyo-Shin-Osaka 42,100, Tokyo-Hakata 63,620 (https://www.travelvoice.jp/20260709-160142).
ANCHORS['tokyo|kyoto'].supreme = 41230;
ANCHORS['tokyo|shin-osaka'].supreme = 42100;
/** @param {string} a @param {string} b */
function anchorFor(a, b) {
  const n = (/** @type {string} */ x) => (x === 'shinagawa' ? 'tokyo' : x);
  const [x, y] = [n(a), n(b)];
  return ANCHORS[`${x}|${y}`] || ANCHORS[`${y}|${x}`] || null;
}

/** Standard adult price for a train/class at regular season (used to derive EX prices). */
function standardAdult(fromId, toId, type, cls, s = 'regular') {
  return baseFare(fareKm(fromId, toId)) + expressFee(fromId, toId, type, cls, s);
}

/**
 * Supreme Class single cabin price per person. Anchored where published; otherwise Green standard +
 * a supplement fitted to the anchors (+22,190 Kyoto, +22,510 Osaka, +32,550 Hakata). MODEL.
 */
function supremePrice(fromId, toId, anchor, markModel) {
  if (anchor?.supreme) return anchor.supreme;
  markModel();
  const km = fareKm(fromId, toId);
  const green = standardAdult(fromId, toId, 'nozomi', 'green');
  const supplement = km <= 552.6 ? 22190 * Math.max(0.35, km / 513.6) : 22510 + ((km - 552.6) / 622.3) * 10040;
  return round10(green + supplement);
}

/** Platt Kodama price tier: A Mon-Thu, B Fri, C weekend/holiday, D peak season. @param {string} date */
function plattTier(date) {
  if (season(date) === 'peak') return 'D';
  if (isWeekendOrHoliday(date)) return 'C';
  return weekday(date) === 5 ? 'B' : 'A';
}
const PLATT_RATIO = { A: 0.791, B: 0.797, C: 0.828, D: 0.914 }; // of Hikari reserved standard (Kyoto/Osaka anchors)
const PLATT_GREEN_RATIO = { A: 0.653, B: 0.657, C: 0.678, D: 0.746 }; // of Hikari Green standard

const SEASON_LABEL = { offpeak: 'off-peak -200', regular: 'regular season', peak: 'peak +200', peakest: 'peakest +400' };
const TYPE_LABEL = { nozomi: 'Nozomi', hikari: 'Hikari', kodama: 'Kodama', mizuho: 'Mizuho', sakura: 'Sakura' };
const CLASS_LABEL = { nonreserved: 'non-reserved', reserved: 'reserved', green: 'Green', gran: 'Gran Class' };

/** Is the whole trip on the Tokaido section (Tokyo..Shin-Osaka)? */
const onTokaido = (a, b) => stationIndex(a) <= stationIndex('shin-osaka') && stationIndex(b) <= stationIndex('shin-osaka');

/**
 * Seeded "discount seats sold out" draw: busier trains lose their quota first. MODEL.
 * @param {Product} product @param {Train} train @param {string} date @param {number} k
 */
function quotaGone(product, train, date, k) {
  const lf = loadFactor(train, date);
  return unit(`quota|${product}|${train.id}|${train.fromId}|${date}`) < lf * lf * k;
}

/**
 * Quote one product for a party on a specific train.
 * @param {{ fromId: string, toId: string, train: Train, seatClass?: SeatClass, product: Product,
 *   passengers?: { adults: number, children: number }, date: string, bookingDate: string }} args
 * @returns {Quote}
 */
export function quote({ fromId, toId, train, seatClass = 'reserved', product, passengers = { adults: 1, children: 0 }, date, bookingDate }) {
  const adults = Math.max(0, passengers.adults ?? 1);
  const children = Math.max(0, passengers.children ?? 0);
  const pax = adults + children;
  const s = season(date);
  const type = train.type;
  const km = fareKm(fromId, toId);
  const p = PRODUCTS[product];
  const anchor = anchorFor(fromId, toId);
  const notes = [];
  let model = false;
  /** @type {string[]} */
  const fails = [];
  const lead = bookingDate ? daysBetween(bookingDate, date) : 0;

  // --- price ---
  const fare = baseFare(km);
  const exp = expressFee(fromId, toId, type, seatClass, s);
  const stdAdult = fare + exp;
  const stdChild = floor10(fare / 2) + floor10(exp / 2);
  let perAdult = stdAdult;
  let perChild = stdChild;
  let bookBy;
  /** @type {{label: string, yen: number}[]} */
  let breakdown = [];
  const fastKey = type === 'nozomi' || type === 'mizuho' ? 'nozomi' : 'hikari';
  const ownPrice = (/** @type {number} */ adult) => { perAdult = adult; perChild = floor10(adult / 2); };

  // seatClass 'gran' = the premium class of the line. On the Tokaido/Sanyo that is the Supreme Class
  // private cabin (since 2026-10-01, ~12 round trips a day, sold online only via smartEX/EX).
  if (seatClass === 'gran') {
    if (!train.supreme) fails.push('Supreme Class cabins run on about 12 Nozomi round trips a day; this train has none');
    if (date < '2026-10-01') fails.push('Supreme Class starts 2026-10-01');
    if (product !== 'smartex' && product !== 'ex-reserve') fails.push('Supreme Class is sold online only (smartEX / EX)');
  }

  switch (product) {
    case 'standard': {
      if (seatClass === 'nonreserved' && type === 'nozomi' && s === 'peakest') fails.push('Nozomi are all-reserved in the peakest season (New Year, Golden Week, Obon)');
      const expLabel = `${TYPE_LABEL[type]} ${CLASS_LABEL[seatClass]} express fee${seatClass === 'reserved' ? ` (${SEASON_LABEL[s]})` : ''}`;
      if (adults) breakdown.push({ label: `Base fare 運賃 × ${adults} adult${adults > 1 ? 's' : ''}`, yen: fare * adults }, { label: `${expLabel} × ${adults}`, yen: exp * adults });
      if (children) breakdown.push({ label: `Child base fare × ${children}`, yen: floor10(fare / 2) * children }, { label: `Child ${expLabel} × ${children}`, yen: floor10(exp / 2) * children });
      break;
    }
    case 'smartex': {
      const a = anchor?.smartex;
      if (seatClass === 'gran') ownPrice(supremePrice(fromId, toId, anchor, () => { model = true; }));
      else if (seatClass === 'nonreserved') ownPrice(stdAdult);
      else if (a?.[fastKey] && seatClass === 'reserved' && s === 'regular') ownPrice(a[fastKey]);
      else ownPrice(stdAdult - 200); // published rule: always 200 yen off reserved/Green
      if (seatClass === 'nonreserved' && type === 'nozomi' && s === 'peakest') fails.push('Nozomi are all-reserved in the peakest season');
      if (pax > 6) fails.push('smartEX books up to 6 people at once');
      break;
    }
    case 'ex-reserve': {
      const a = anchor?.exReserve;
      // Member prices are year-round (no seasonal surcharge): published 13,680 vs 14,170 Tokyo-Kyoto.
      const reg = standardAdult(fromId, toId, type, seatClass, 'regular');
      if (seatClass === 'gran') { ownPrice(supremePrice(fromId, toId, anchor, () => { model = true; })); break; }
      const exact = seatClass === 'green' ? undefined : seatClass === 'nonreserved' ? a?.nonreserved : a?.[fastKey];
      if (exact) ownPrice(exact);
      else {
        // MODEL: member discount 490 yen at 400-600 km (Kyoto/Osaka), growing ~0.27 yen/km beyond
        // (published Hiroshima -580, Hakata -650); 250 yen for non-reserved; scaled down below 450 km.
        model = true;
        const d = seatClass === 'nonreserved' ? 250 : 490 + Math.max(0, km - 560) * 0.27;
        ownPrice(reg - round10(d * Math.min(1, km / 450)));
      }
      if (pax > 6) fails.push('EX books up to 6 people at once');
      notes.push('Requires the paid EX membership (1,100 yen/year), not included.');
      break;
    }
    case 'ex-hayatoku-21': {
      const fastOk = type === 'nozomi' || ((type === 'mizuho' || type === 'sakura') && !onTokaido(fromId, toId) && date >= '2026-03-13');
      if (!fastOk) fails.push('EX早特21 is Nozomi only (Mizuho/Sakura on Sanyo-Kyushu trips)');
      if (seatClass !== 'reserved') fails.push('EX早特21 is ordinary reserved seats only');
      if (!(stationById(fromId).stops.nozomi && stationById(toId).stops.nozomi) || km < 300) fails.push('EX早特21 is sold only between major Nozomi stations 300+ km apart');
      if (lead < 21) fails.push(`must book 21+ days ahead (only ${lead} days left)`);
      if (s === 'peakest') fails.push('not sold in the peakest season');
      if (pax > 6) fails.push('up to 6 people');
      if (!fails.length && quotaGone(product, train, date, 0.7)) fails.push('discount seats on this train are sold out');
      if (anchor?.hayatoku21) ownPrice(anchor.hayatoku21);
      else {
        // MODEL: 12% off up to Shin-Osaka (published Kyoto/Osaka), deepening to 25% at Hakata (published Hiroshima/Hakata).
        model = true;
        const ratio = km <= 560 ? 0.88 : 0.88 - ((Math.min(km, 1175) - 560) / 615) * 0.13;
        ownPrice(round10(standardAdult(fromId, toId, 'nozomi', 'reserved') * ratio));
      }
      bookBy = `${addDays(date, -21)} 23:30 (21 days before)`;
      break;
    }
    case 'ex-hayatoku': {
      // Hikari/Kodama within the Tokaido section; Nozomi on Tokaido->Sanyo through trips (published
      // Tokyo-Hiroshima 16,380 and Tokyo-Hakata 18,620 are Nozomi prices).
      const through = !onTokaido(fromId, toId) && Math.min(stationIndex(fromId), stationIndex(toId)) < stationIndex('shin-osaka');
      const typeOk = through ? type === 'nozomi' : type === 'hikari' || type === 'kodama';
      if (!typeOk) fails.push(through ? 'EX早特7 on trips beyond Shin-Osaka is Nozomi only' : 'EX早特7 is Hikari/Kodama only');
      if (seatClass !== 'reserved') fails.push('EX早特7 is ordinary reserved seats only');
      if (km < 100 || (!through && !onTokaido(fromId, toId))) fails.push('EX早特7 covers Tokaido (and Tokaido-Sanyo) trips of 100+ km');
      if (lead < 7) fails.push(`must book 7+ days ahead (only ${lead} days left)`);
      if (s === 'peakest') fails.push('not sold in the peakest season');
      if (pax > 6) fails.push('up to 6 people');
      if (!fails.length && quotaGone(product, train, date, 0.5)) fails.push('discount seats on this train are sold out');
      if (through && anchor?.hayatoku7Nozomi) ownPrice(anchor.hayatoku7Nozomi);
      else if (!through && anchor?.hayatoku7) ownPrice(anchor.hayatoku7);
      else if (through) { model = true; ownPrice(round10(standardAdult(fromId, toId, 'nozomi', 'reserved') * 0.8)); }
      else { model = true; ownPrice(round10(standardAdult(fromId, toId, 'hikari', 'reserved') * 0.862)); }
      bookBy = `${addDays(date, -7)} 23:30 (7 days before)`;
      break;
    }
    case 'ex-family-hayatoku-7': {
      if (type !== 'hikari' && type !== 'kodama') fails.push('Family Hayatoku is Hikari/Kodama only');
      if (seatClass !== 'reserved') fails.push('ordinary reserved seats only');
      if (!onTokaido(fromId, toId) || km < 100) fails.push('covers Tokaido trips of 100+ km');
      if (pax < 2 || pax > 6) fails.push('needs 2-6 travellers');
      if (!isWeekendOrHoliday(date)) fails.push('weekends and holidays only');
      if (lead < 7) fails.push(`must book 7+ days ahead (only ${lead} days left)`);
      if (s === 'peakest') fails.push('not sold in the peakest season');
      if (!fails.length && quotaGone(product, train, date, 0.5)) fails.push('discount seats on this train are sold out');
      if (anchor?.family7) ownPrice(anchor.family7);
      else { model = true; ownPrice(round10(standardAdult(fromId, toId, 'hikari', 'reserved') * 0.827)); }
      bookBy = `${addDays(date, -7)} 23:30 (7 days before)`;
      break;
    }
    case 'ex-green-hayatoku': {
      if (seatClass !== 'green') fails.push('Green car only');
      if (!['nozomi', 'hikari', 'kodama'].includes(type)) fails.push('Nozomi, Hikari or Kodama only');
      if (!onTokaido(fromId, toId)) fails.push('Tokaido section only');
      if (lead < 3) fails.push(`must book 3+ days ahead (only ${lead} days left)`);
      if (s === 'peakest') fails.push('not sold in the peakest season');
      if (pax > 6) fails.push('up to 6 people');
      if (!fails.length && quotaGone(product, train, date, 0.4)) fails.push('discount Green seats on this train are sold out');
      const a = anchor?.greenHayatoku?.[type];
      if (a) ownPrice(a);
      else {
        model = true;
        const r = { nozomi: 0.159, hikari: 0.246, kodama: 0.288 }[type] ?? 0.2;
        ownPrice(round10(standardAdult(fromId, toId, type, 'green') * (1 - r)));
      }
      bookBy = `${addDays(date, -3)} 23:30 (3 days before)`;
      break;
    }
    case 'platt-kodama': {
      if (type !== 'kodama') fails.push('Platt Kodama is Kodama only');
      if (seatClass !== 'reserved' && seatClass !== 'green') fails.push('reserved or Green seats only');
      if (!onTokaido(fromId, toId) || km < 80) fails.push('Tokaido section, 80+ km');
      if (lead < 1) fails.push('must book by 23:30 the day before');
      if (s === 'peakest') fails.push('not sold in the peakest season');
      if (!fails.length && quotaGone(product, train, date, 0.35)) fails.push('Platt Kodama seats on this train are sold out');
      const tier = plattTier(date);
      const a = (seatClass === 'green' ? anchor?.plattGreen : anchor?.platt)?.[tier];
      if (a) ownPrice(a);
      else {
        model = true;
        const ratio = (seatClass === 'green' ? PLATT_GREEN_RATIO : PLATT_RATIO)[tier];
        ownPrice(round10(standardAdult(fromId, toId, 'hikari', seatClass === 'green' ? 'green' : 'reserved') * ratio));
      }
      notes.push(`Price tier ${tier} (A Mon-Thu, B Fri, C weekend/holiday, D peak). Includes one drink coupon (up to 320 yen) or a local experience coupon.`);
      bookBy = `${addDays(date, -1)} 23:30 (day before)`;
      break;
    }
    default:
      throw new Error(`Unknown product ${product}`);
  }

  // Sales window: reserved tickets go on sale at 10:00 one month before; EX takes advance requests a week earlier.
  if (bookingDate) {
    if (lead < 0) fails.push('travel date has passed');
    const opens = oneMonthBefore(date);
    const exProduct = product !== 'standard' && product !== 'platt-kodama';
    if (bookingDate < opens) {
      if (exProduct && bookingDate >= addDays(opens, -7)) notes.push(`Advance request (事前申込): confirmed when sales open on ${opens} 10:00.`);
      else fails.push(`on sale from ${opens} 10:00`);
    }
  }

  if (product !== 'standard') {
    breakdown = [];
    if (adults) breakdown.push({ label: `${p.name} × ${adults} adult${adults > 1 ? 's' : ''}`, yen: perAdult * adults });
    if (children) breakdown.push({ label: `${p.name} child × ${children}`, yen: perChild * children });
    if (product !== 'smartex' && product !== 'ex-reserve') {
      notes.push(`Saves ${(stdAdult - perAdult).toLocaleString('en-US')} yen per adult vs the standard ticket for this train.`);
    }
  }
  if (model) notes.push('MODEL price: derived from the published Tokyo-Kyoto/Shin-Osaka discounts, not a published fare for this pair.');
  if (!anchor && product === 'standard' && !['tokyo', 'shinagawa'].includes(fromId) && !['tokyo', 'shinagawa'].includes(toId)) {
    notes.push('Fare from the JR distance table; express fee from distance bands fitted to published fares (may differ by a few hundred yen on Sanyo-only pairs).');
  }
  if (date >= '2027-07-01' && (type === 'nozomi' || type === 'mizuho') && seatClass === 'reserved') {
    notes.push('JR has announced a Nozomi/Mizuho reserved-seat increase from 2027-07-01 (Tokyo-Shin-Osaka +700 yen); not applied here.');
  }

  const total = perAdult * adults + perChild * children;
  /** @type {Quote} */
  const q = {
    product, productName: p.name, seatClass, eligible: fails.length === 0,
    perAdult, perChild, total, breakdown, changeRule: p.changeRule, refundRule: p.refundRule, notes, model, source: p.source,
  };
  if (fails.length) q.reason = fails[0];
  if (bookBy) q.bookBy = bookBy;
  return q;
}

/**
 * All products for this train/class, eligible first, cheapest first.
 * @param {Omit<Parameters<typeof quote>[0], 'product'>} args
 * @returns {Quote[]}
 */
export function bestQuotes(args) {
  return /** @type {Product[]} */ (Object.keys(PRODUCTS))
    .map((product) => quote({ ...args, product }))
    .sort((a, b) => Number(b.eligible) - Number(a.eligible) || a.total - b.total || a.product.localeCompare(b.product));
}
