/**
 * Deterministic pattern timetable for the Tokaido + Sanyo Shinkansen.
 *
 * Not the real timetable (that is licensed data), but built to mirror its published structure:
 * - Tokaido "Nozomi 12-per-hour" pattern since the March 2020 revision: up to 12 Nozomi an hour
 *   when extra (臨時) trains run, a base of ~6-7 regular Nozomi, plus 2 Hikari and 2 Kodama an hour
 *   (JR Central 2020 timetable revision; see RESEARCH.md for the citation).
 * - Extras run on weekends/holidays, in peak seasons and at weekday commuter/business peaks
 *   (JR Central adds 臨時 trains by demand; see the 2026 departure board below).
 * - First departures from Tokyo 06:00 (Nozomi 1 to Hakata); last Nozomi to Shin-Osaka 21:24;
 *   no train runs after ~24:00 (overnight maintenance window). Matches the 2026 Tokyo departure board
 *   (e.g. https://ekitan.com/transit/shinkansen/section/sf-2590/st-5198 lists Nozomi 1 06:00).
 * - Running times: Tokyo-Kyoto Nozomi ~2h12-2h16, Hikari ~2h40, Kodama ~3h40; Tokyo-Shin-Osaka
 *   Nozomi ~2h27-2h31; Tokyo-Hakata ~4h55 (all consistent with the ekitan board above).
 * - Mizuho / Sakura (Kyushu through trains, 8 cars) only between Shin-Osaka and Hakata.
 *
 * MODEL: exact minutes, train numbers and stop patterns are synthetic. Running time = a per-station
 * "pass curve" (minutes for a non-stop run from Tokyo) + 1.5 min accel/brake per stop + dwell.
 * Kodama and some Hikari wait 4-8 min at stations to be overtaken (deterministic per train/station).
 */
import { STATIONS, stationIndex, stationById } from './stations.js';
import { isWeekendOrHoliday } from './time.js';
import { seeded } from './rng.js';
import { season } from './calendar.js';

/**
 * @typedef {import('./stations.js').TrainType} TrainType
 * @typedef {{ stationId: string, arrMin: number|null, depMin: number|null }} Stop
 * @typedef {{ id: string, type: TrainType, number: number, name: string, fromId: string, toId: string,
 *   depMin: number, arrMin: number, durationMin: number, stops: Stop[], originId: string,
 *   terminusId: string, consist: string, cars: 16|8, direction: 'down'|'up', extra: boolean,
 *   continuesTo?: string, supreme: boolean }} Train
 * `supreme` (additive): this N700S set has Supreme Class private cabins (cars 7 and 10), launched
 * 2026-10-01 on about 12 round trips a day (https://www.travelvoice.jp/20260709-160142). MODEL: we
 * put them on the :00 Nozomi in odd hours and the :36 Nozomi in even hours, 07-18.
 */

/** Minutes of a non-stop run from Tokyo to each station (MODEL tuned to published running times). */
const CURVE = {
  tokyo: 0, shinagawa: 6.5, 'shin-yokohama': 16.5, odawara: 31, atami: 39, mishima: 45, 'shin-fuji': 52,
  shizuoka: 59.5, kakegawa: 69.5, hamamatsu: 76, toyohashi: 82.5, 'mikawa-anjo': 85, nagoya: 89,
  'gifu-hashima': 99, maibara: 110.5, kyoto: 125, 'shin-osaka': 137,
};
const SANYO_OFFSET = {
  'shin-kobe': 12.5, 'nishi-akashi': 18, himeji: 25.5, aioi: 31, okayama: 40, 'shin-kurashiki': 46,
  fukuyama: 53, 'shin-onomichi': 58, mihara: 61.5, 'higashi-hiroshima': 70, hiroshima: 77,
  'shin-iwakuni': 86, tokuyama: 95, 'shin-yamaguchi': 103, asa: 110, 'shin-shimonoseki': 116,
  kokura: 120, hakata: 127,
};
for (const [k, v] of Object.entries(SANYO_OFFSET)) CURVE[k] = CURVE['shin-osaka'] + v;

const ACCEL_MIN = 1.5;
const LAST_ARRIVAL = 24 * 60; // nothing runs past midnight (maintenance window)

/** Stop patterns (intermediate + terminal stops beyond the origin), always written westbound. */
const PATTERNS = {
  'nozomi-fast': ['tokyo', 'shinagawa', 'shin-yokohama', 'nagoya', 'kyoto', 'shin-osaka', 'shin-kobe', 'okayama', 'hiroshima', 'kokura', 'hakata'],
  'nozomi-stopping': ['tokyo', 'shinagawa', 'shin-yokohama', 'nagoya', 'kyoto', 'shin-osaka', 'shin-kobe', 'himeji', 'okayama', 'fukuyama', 'hiroshima', 'shin-yamaguchi', 'kokura', 'hakata'],
  'nozomi-tokuyama': ['tokyo', 'shinagawa', 'shin-yokohama', 'nagoya', 'kyoto', 'shin-osaka', 'shin-kobe', 'okayama', 'hiroshima', 'tokuyama', 'kokura', 'hakata'],
  'nozomi-hiro': ['tokyo', 'shinagawa', 'shin-yokohama', 'nagoya', 'kyoto', 'shin-osaka', 'shin-kobe', 'himeji', 'okayama', 'fukuyama', 'hiroshima'],
  'hikari-west': ['tokyo', 'shinagawa', 'shin-yokohama', 'odawara', 'mishima', 'nagoya', 'gifu-hashima', 'maibara', 'kyoto', 'shin-osaka', 'shin-kobe', 'nishi-akashi', 'himeji', 'aioi', 'okayama'],
  'hikari-shizuoka': ['tokyo', 'shinagawa', 'shin-yokohama', 'shizuoka', 'hamamatsu', 'toyohashi', 'nagoya', 'kyoto', 'shin-osaka'],
  mizuho: ['shin-osaka', 'shin-kobe', 'okayama', 'hiroshima', 'kokura', 'hakata'],
  sakura: ['shin-osaka', 'shin-kobe', 'himeji', 'okayama', 'fukuyama', 'hiroshima', 'tokuyama', 'shin-yamaguchi', 'kokura', 'hakata'],
};

/** Number series per (type, service); down trains odd, up trains even (JR convention). */
const SERIES = {
  'nozomi-hakata': 1, 'nozomi-hiroshima': 101, 'nozomi-shin-osaka': 201, 'nozomi-extra': 371, 'nozomi-nagoya': 431,
  'hikari-okayama': 631, 'hikari-shin-osaka': 501, 'hikari-short': 661,
  'kodama-shin-osaka': 701, 'kodama-nagoya': 751, 'kodama-short': 791, 'kodama-sanyo': 831,
  'mizuho-hakata': 601, 'sakura-hakata': 541,
};

/**
 * Hourly slot list for trains leaving Tokyo (down) / arriving towards Tokyo (up, mirrored).
 * `extra` trains run only when demand rules say so (see runsExtra).
 * @param {number} h
 */
function tokaidoSlots(h) {
  if (h === 21) {
    return [
      { m: 0, type: 'nozomi', to: 'shin-osaka', pat: 'nozomi-fast', series: 'nozomi-shin-osaka' },
      { m: 3, type: 'hikari', to: 'nagoya', pat: 'hikari-west', series: 'hikari-short' },
      { m: 9, type: 'nozomi', to: 'shin-osaka', pat: 'nozomi-fast', series: 'nozomi-shin-osaka' },
      { m: 12, type: 'nozomi', to: 'shin-osaka', pat: 'nozomi-fast', series: 'nozomi-shin-osaka' },
      { m: 24, type: 'nozomi', to: 'shin-osaka', pat: 'nozomi-fast', series: 'nozomi-shin-osaka', note: 'last Nozomi to Shin-Osaka' },
      { m: 27, type: 'kodama', to: 'shizuoka', series: 'kodama-short' },
      { m: 33, type: 'hikari', to: 'nagoya', pat: 'hikari-shizuoka', series: 'hikari-short' },
      { m: 45, type: 'nozomi', to: 'nagoya', pat: 'nozomi-fast', series: 'nozomi-nagoya' },
      { m: 57, type: 'kodama', to: 'mishima', series: 'kodama-short' },
    ];
  }
  if (h === 22) {
    return [
      { m: 0, type: 'nozomi', to: 'nagoya', pat: 'nozomi-fast', series: 'nozomi-nagoya' },
      { m: 15, type: 'kodama', to: 'mishima', series: 'kodama-short' },
    ];
  }
  return [
    { m: 0, type: 'nozomi', to: h <= 18 ? 'hakata' : 'shin-osaka', pat: 'nozomi-fast', series: h <= 18 ? 'nozomi-hakata' : 'nozomi-shin-osaka' },
    { m: 3, type: 'hikari', to: h <= 19 ? 'okayama' : 'shin-osaka', pat: 'hikari-west', series: h <= 19 ? 'hikari-okayama' : 'hikari-shin-osaka' },
    { m: 6, type: 'nozomi', to: 'shin-osaka', pat: 'nozomi-fast', series: 'nozomi-extra', extra: 'weekend-morning' },
    { m: 9, type: 'nozomi', to: 'shin-osaka', pat: 'nozomi-fast', series: 'nozomi-shin-osaka' },
    { m: 12, type: 'nozomi', to: h <= 17 ? 'hakata' : h <= 19 ? 'hiroshima' : 'shin-osaka', pat: 'nozomi-stopping', series: h <= 17 ? 'nozomi-hakata' : h <= 19 ? 'nozomi-hiroshima' : 'nozomi-shin-osaka' },
    { m: 21, type: 'nozomi', to: 'shin-osaka', pat: 'nozomi-fast', series: 'nozomi-extra', extra: 'demand' },
    { m: 27, type: 'kodama', to: h <= 19 ? 'shin-osaka' : 'nagoya', series: h <= 19 ? 'kodama-shin-osaka' : 'kodama-nagoya' },
    { m: 30, type: 'nozomi', to: h <= 19 ? 'hiroshima' : 'shin-osaka', pat: 'nozomi-hiro', series: h <= 19 ? 'nozomi-hiroshima' : 'nozomi-shin-osaka' },
    { m: 33, type: 'hikari', to: 'shin-osaka', pat: 'hikari-shizuoka', series: 'hikari-shin-osaka' },
    { m: 36, type: 'nozomi', to: 'shin-osaka', pat: 'nozomi-fast', series: 'nozomi-shin-osaka' },
    { m: 42, type: 'nozomi', to: 'shin-osaka', pat: 'nozomi-fast', series: 'nozomi-extra', extra: 'demand' },
    { m: 48, type: 'nozomi', to: 'shin-osaka', pat: 'nozomi-fast', series: 'nozomi-extra', extra: 'demand' },
    { m: 51, type: 'nozomi', to: h <= 18 ? 'hakata' : 'shin-osaka', pat: 'nozomi-tokuyama', series: h <= 18 ? 'nozomi-hakata' : 'nozomi-shin-osaka' },
    { m: 57, type: 'kodama', to: 'nagoya', series: 'kodama-nagoya' },
  ];
}

/** Sanyo-only services (origin Shin-Osaka for down, mirrored for up). @param {number} h */
function sanyoSlots(h) {
  const out = [];
  if (h >= 6 && h <= 21) out.push({ m: 50, type: 'sakura', from: 'shin-osaka', to: 'hakata', pat: 'sakura', series: 'sakura-hakata', continuesTo: 'kagoshima-chuo' });
  if ([6, 7, 8, 17, 18, 19].includes(h)) out.push({ m: 20, type: 'mizuho', from: 'shin-osaka', to: 'hakata', pat: 'mizuho', series: 'mizuho-hakata', continuesTo: 'kagoshima-chuo' });
  if (h >= 6 && h <= 22) {
    out.push({ m: 15, type: 'kodama', from: 'shin-osaka', to: 'okayama', series: 'kodama-sanyo', cars: 8 });
    out.push({ m: 5, type: 'kodama', from: 'hiroshima', to: 'hakata', series: 'kodama-sanyo', cars: 8 });
  }
  return out;
}

/**
 * Do demand-driven extra Nozomi run on this date/hour? (weekends, holidays, peak seasons,
 * weekday business peaks). Weekend-morning extras only Sat/Sun/holiday 06-09.
 * @param {string} date @param {number} h @param {string} kind
 */
function runsExtra(date, h, kind) {
  const weekend = isWeekendOrHoliday(date);
  if (kind === 'weekend-morning') return weekend && h >= 6 && h <= 9;
  const s = season(date);
  if (weekend || s === 'peak' || s === 'peakest') return h >= 6 && h <= 20;
  return [7, 8, 16, 17, 18, 19].includes(h);
}

/**
 * Stop list (westbound order) for a service between two ends.
 * @param {TrainType} type @param {string} a westmost-first start @param {string} b end @param {string|undefined} pat
 */
function stopIds(type, a, b, pat) {
  const ia = stationIndex(a);
  const ib = stationIndex(b);
  if (!pat) {
    // Kodama: every station where Kodama stop.
    return STATIONS.slice(ia, ib + 1).filter((s) => s.stops[type]).map((s) => s.id);
  }
  return PATTERNS[pat].filter((id) => {
    const i = stationIndex(id);
    return i >= ia && i <= ib && stationById(id).stops[type];
  });
}

/**
 * Build the timed stop list. `ids` are in travel order.
 * @param {string} key unique per train (seed) @param {TrainType} type @param {string[]} ids @param {number} dep0
 * @returns {Stop[]}
 */
function timeStops(key, type, ids, dep0) {
  const rng = seeded(`tt|${key}`);
  const slack = rng() * 2; // per-train timetable padding 0-2 min, spread over the run
  const totalCurve = Math.abs(CURVE[ids[ids.length - 1]] - CURVE[ids[0]]) || 1;
  /** @type {Stop[]} */
  const stops = [{ stationId: ids[0], arrMin: null, depMin: dep0 }];
  let t = dep0;
  for (let i = 1; i < ids.length; i++) {
    const run = Math.abs(CURVE[ids[i]] - CURVE[ids[i - 1]]);
    t += run + ACCEL_MIN + slack * (run / totalCurve);
    const arr = Math.round(t);
    if (i === ids.length - 1) {
      stops.push({ stationId: ids[i], arrMin: arr, depMin: null });
      break;
    }
    let dwell = 1;
    if (type === 'kodama') dwell = rng() < 0.65 ? 5 + Math.floor(rng() * 5) : 1;
    else if (type === 'hikari') dwell = rng() < 0.6 ? 5 + Math.floor(rng() * 4) : 1;
    else if (ids[i] === 'shin-osaka') dwell = 2; // crew change for through trains
    const dep = arr + dwell;
    stops.push({ stationId: ids[i], arrMin: arr, depMin: dep });
    t = dep;
  }
  return stops;
}

/** @type {Map<string, Train[]>} */
const CACHE = new Map();

/**
 * All trains running on `date` (full runs, origin -> terminus).
 * @param {string} date
 * @returns {Train[]}
 */
export function dayTimetable(date) {
  const hit = CACHE.get(date);
  if (hit) return hit;
  /** @type {any[]} */
  const raw = [];
  for (let h = 6; h <= 22; h++) {
    for (const slot of [...tokaidoSlots(h), ...sanyoSlots(h)]) {
      if (slot.extra && !runsExtra(date, h, slot.extra)) continue;
      const west = slot.from || 'tokyo';
      for (const dir of /** @type {const} */ (['down', 'up'])) {
        const ids = stopIds(slot.type, west, slot.to, slot.pat);
        if (dir === 'up') ids.reverse();
        const dep0 = h * 60 + slot.m;
        raw.push({ slot, dir, ids, dep0, h });
      }
    }
  }
  raw.sort((a, b) => a.dep0 - b.dep0 || a.slot.m - b.slot.m);
  /** @type {Record<string, number>} */
  const counters = {};
  /** @type {Train[]} */
  const trains = [];
  for (const r of raw) {
    const { slot, dir, ids, dep0 } = r;
    const ckey = `${slot.series}|${dir}`;
    const n = counters[ckey] ?? 0;
    counters[ckey] = n + 1;
    const number = SERIES[slot.series] + 2 * n + (dir === 'up' ? 1 : 0);
    const id = `${slot.type}-${number}`;
    const stops = timeStops(`${id}|${slot.series}`, slot.type, ids, dep0);
    const last = stops[stops.length - 1];
    if (/** @type {number} */ (last.arrMin) > LAST_ARRIVAL) continue;
    const cars = slot.cars ?? (slot.type === 'mizuho' || slot.type === 'sakura' ? 8 : 16);
    const supreme = slot.type === 'nozomi' && r.h >= 7 && r.h <= 18 && ((slot.m === 0 && r.h % 2 === 1) || (slot.m === 36 && r.h % 2 === 0));
    const consist = cars === 8 ? 'N700 (8-car)' : supreme ? 'N700S' : seeded(`consist|${id}`)() < 0.25 ? 'N700A' : 'N700S';
    const name = `${slot.type[0].toUpperCase()}${slot.type.slice(1)} ${number}`;
    trains.push({
      id, type: slot.type, number, name,
      fromId: ids[0], toId: ids[ids.length - 1], depMin: dep0, arrMin: /** @type {number} */ (last.arrMin),
      durationMin: /** @type {number} */ (last.arrMin) - dep0, stops,
      originId: ids[0], terminusId: ids[ids.length - 1], consist, cars, direction: dir,
      extra: Boolean(slot.extra), supreme, ...(slot.continuesTo ? { continuesTo: slot.continuesTo } : {}),
    });
  }
  CACHE.set(date, trains);
  return trains;
}

/**
 * View of a train between two of its stops (fromId/toId/depMin/arrMin/durationMin set to the leg).
 * Returns null if the train does not stop at both in that order.
 * @param {Train} t @param {string} fromId @param {string} toId
 * @returns {Train|null}
 */
export function legOf(t, fromId, toId) {
  const i = t.stops.findIndex((s) => s.stationId === fromId);
  const j = t.stops.findIndex((s) => s.stationId === toId);
  if (i < 0 || j < 0 || j <= i) return null;
  const depMin = /** @type {number} */ (t.stops[i].depMin);
  const arrMin = /** @type {number} */ (t.stops[j].arrMin);
  return { ...t, fromId, toId, depMin, arrMin, durationMin: arrMin - depMin };
}

/**
 * Direct trains from `fromId` to `toId` on `date`, departing in [afterMin, beforeMin], sorted by
 * departure (then arrival).
 * @param {string} date
 * @param {string} fromId
 * @param {string} toId
 * @param {{ afterMin?: number, beforeMin?: number }} [opts]
 * @returns {Train[]}
 */
export function trainsBetween(date, fromId, toId, { afterMin = 0, beforeMin = 1440 * 1.25 } = {}) {
  if (fromId === toId) return [];
  const out = [];
  for (const t of dayTimetable(date)) {
    const leg = legOf(t, fromId, toId);
    if (leg && leg.depMin >= afterMin && leg.depMin <= beforeMin) out.push(leg);
  }
  return out.sort((a, b) => a.depMin - b.depMin || a.arrMin - b.arrMin);
}

/**
 * A train by id on a date. Full run by default; pass fromId/toId (additive) to get that leg.
 * @param {string} date @param {string} id @param {string} [fromId] @param {string} [toId]
 * @returns {Train|null}
 */
export function trainById(date, id, fromId, toId) {
  const t = dayTimetable(date).find((x) => x.id === id);
  if (!t) return null;
  if (fromId && toId) return legOf(t, fromId, toId);
  return { ...t };
}
