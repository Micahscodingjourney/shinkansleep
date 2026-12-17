/**
 * Seat maps, simulated occupancy and seat recommendation.
 *
 * Layout (N700S / N700A 16-car, Tokaido "Nozomi" formation):
 * - car 1 at the Hakata/Shin-Osaka end, car 16 at the Tokyo end
 * - non-reserved cars: Nozomi 1-3, Hikari 1-5, Kodama 1-7; during the peakest seasons
 *   (New Year, Golden Week, Obon) Nozomi are all-reserved (JR Central rule since 2023/24 New Year,
 *   see https://tabiris.com/archives/shinkansen-tokyo-kyoto2026/)
 * - Green cars 8-10, 2+2 (A-B | C-D); ordinary cars 3+2 (A-B-C | D-E), E/D side = Mt Fuji side westbound
 * - last row of every ordinary car = "特大荷物スペースつき座席" (oversized-baggage seats, reservation
 *   required for bags 160-250 cm, since May 2020)
 * - car 7 = S Work car (laptop/phone-friendly) on all 16-car Tokaido trains
 * - N700S has an outlet at every seat; N700A/8-car sets at window seats and front/back rows
 * Row counts per car approximate the N700S seat chart (1,319 seats real vs 1,335 here: MODEL).
 * 8-car Mizuho/Sakura/Sanyo Kodama: cars 1-3 non-reserved 3+2, 4-5 and 7-8 reserved 2+2, car 6 Green.
 * Source for the formation: JR Central seat guide https://global.jr-central.co.jp/en/ (Seat map
 * section) and the JR Central N700S fact sheet; row counts MODEL.
 *
 * Occupancy is SIMULATED (seeded): load factor by hour, direction, weekday, season and train type.
 */
import { seeded, unit } from './rng.js';
import { weekday, isWeekendOrHoliday, addDays } from './time.js';
import { season } from './calendar.js';
import { stationIndex, primaryExit } from './stations.js';

/**
 * @typedef {'nonreserved'|'reserved'|'green'|'gran'} SeatClass
 * @typedef {'window'|'aisle'|'middle'|'fuji'|'oversized'|'nearDoor'|'outlet'|'quietZone'|'tableRow'|'s-work'} SeatFeature
 * @typedef {{ id: string, car: number, row: number, letter: string, cls: SeatClass, taken: boolean,
 *   features: SeatFeature[] }} Seat
 * @typedef {{ no: number, cls: SeatClass, rows: number, letters: string[], seats: Seat[], note?: string,
 *   occupancy: number }} Car
 * @typedef {{ seatIds: string[], score: number, reasons: string[], car: number }} Recommendation
 * @typedef {import('./timetable.js').Train} Train
 */

const ROWS16 = { 1: 13, 2: 20, 3: 17, 4: 20, 5: 18, 6: 20, 7: 15, 8: 17, 9: 16, 10: 17, 11: 15, 12: 20, 13: 18, 14: 20, 15: 16, 16: 15 };
const ROWS8 = { 1: 12, 2: 20, 3: 20, 4: 14, 5: 18, 6: 6, 7: 18, 8: 14 };
const NONRES16 = { nozomi: [1, 2, 3], hikari: [1, 2, 3, 4, 5], kodama: [1, 2, 3, 4, 5, 6, 7] };

/**
 * Which window side faces Mt Fuji (visible roughly between Mishima and Shin-Fuji, north side of the
 * line): seat E on westbound (down) trains, seat A on eastbound (up) trains. null if the trip does
 * not pass that section. Source: JR Central "Mt. Fuji is visible from seat E (ordinary) / D (Green)
 * going towards Osaka" https://global.jr-central.co.jp/en/ (travel tips).
 * @param {string} fromId @param {string} toId
 * @returns {'E'|'A'|null}
 */
export function fujiSide(fromId, toId) {
  const a = stationIndex(fromId);
  const b = stationIndex(toId);
  const lo = Math.min(a, b);
  const hi = Math.max(a, b);
  if (lo > stationIndex('mishima') || hi < stationIndex('shin-fuji')) return null;
  return b > a ? 'E' : 'A';
}

/** Hourly base load (share of seats taken) for a weekday, by departure hour. MODEL. */
const WEEKDAY_LOAD = [0, 0, 0, 0, 0, 0, 0.55, 0.85, 0.85, 0.7, 0.55, 0.45, 0.4, 0.4, 0.45, 0.5, 0.6, 0.8, 0.88, 0.82, 0.65, 0.5, 0.4, 0.35];
const WEEKEND_LOAD = [0, 0, 0, 0, 0, 0, 0.5, 0.75, 0.82, 0.8, 0.7, 0.6, 0.55, 0.55, 0.55, 0.6, 0.65, 0.7, 0.7, 0.65, 0.55, 0.45, 0.35, 0.3];
const TYPE_LOAD = { nozomi: 1, hikari: 0.85, kodama: 0.55, mizuho: 0.95, sakura: 0.8 };
const SEASON_LOAD = { offpeak: 0.85, regular: 1, peak: 1.12, peakest: 1.3 };

/**
 * Simulated share of reserved seats already sold on this train leg (0.05..0.95). MODEL:
 * business peaks on weekday mornings/evenings, Friday-evening and Saturday-morning leisure rush
 * out of Tokyo, Sunday-evening return rush into Tokyo, quieter midday; scaled by season and type.
 * @param {Train} train @param {string} date
 */
export function loadFactor(train, date) {
  const h = Math.min(23, Math.floor(train.depMin / 60));
  const wd = weekday(date);
  const weekend = isWeekendOrHoliday(date);
  let lf = (weekend ? WEEKEND_LOAD : WEEKDAY_LOAD)[h] || 0.3;
  const down = train.direction === 'down';
  if (wd === 5 && h >= 16 && h <= 20) lf *= 1.15; // Friday evening
  if (wd === 6 && down && h >= 7 && h <= 10) lf *= 1.1; // Saturday morning leisure out of Tokyo
  if ((wd === 0 || (weekend && !isWeekendOrHoliday(addDays(date, 1)))) && !down && h >= 15 && h <= 20) lf *= 1.25; // last day off, back to Tokyo
  lf *= TYPE_LOAD[train.type] * SEASON_LOAD[season(date)];
  lf += (unit(`lf|${train.id}|${date}`) - 0.5) * 0.12;
  return Math.max(0.05, Math.min(0.95, lf));
}

/**
 * @param {Train} train
 * @param {string} date
 * @param {{ seed?: string }} [opts]
 * @returns {Car[]}
 */
export function seatMap(train, date, { seed } = {}) {
  const rng = seeded(`seats|${train.id}|${train.fromId}|${train.toId}|${date}|${seed ?? ''}`);
  const lf = loadFactor(train, date);
  const fuji = fujiSide(train.fromId, train.toId);
  const weekend = isWeekendOrHoliday(date);
  const is16 = train.cars === 16;
  const rowsBy = is16 ? ROWS16 : ROWS8;
  const allReserved = train.type === 'nozomi' && season(date) === 'peakest';
  const nonres = is16 ? (allReserved ? [] : NONRES16[/** @type {'nozomi'|'hikari'|'kodama'} */ (train.type)] ?? [1, 2, 3]) : [1, 2, 3];
  const outletEverywhere = train.consist === 'N700S';
  /** @type {Car[]} */
  const cars = [];
  for (let no = 1; no <= train.cars; no++) {
    const green = is16 ? no >= 8 && no <= 10 : no === 6;
    /** @type {SeatClass} */
    const cls = green ? 'green' : nonres.includes(no) ? 'nonreserved' : 'reserved';
    const twoTwo = green || (!is16 && no >= 4);
    const letters = twoTwo ? ['A', 'B', 'C', 'D'] : ['A', 'B', 'C', 'D', 'E'];
    const rows = rowsBy[no];
    const sWork = is16 && no === 7;
    const carLf = Math.max(0.03, Math.min(0.99, lf * (green ? 0.75 : 1) * (0.9 + rng() * 0.2)));
    const fujiLetter = fuji === 'E' ? (twoTwo ? 'D' : 'E') : fuji === 'A' ? 'A' : null;
    /** @type {Seat[]} */
    const seats = [];
    let taken = 0;
    for (let row = 1; row <= rows; row++) {
      for (const letter of letters) {
        /** @type {SeatFeature[]} */
        const f = [];
        const window = letter === 'A' || letter === letters[letters.length - 1];
        const aisle = twoTwo ? letter === 'B' || letter === 'C' : letter === 'C' || letter === 'D';
        if (window) f.push('window');
        if (aisle) f.push('aisle');
        if (!window && !aisle) f.push('middle');
        if (window && letter === fujiLetter) f.push('fuji');
        if (row === rows && !green) f.push('oversized');
        if (row <= 2 || row >= rows - 1) f.push('nearDoor');
        if (outletEverywhere || window || row === 1 || row === rows) f.push('outlet');
        if (green || (!sWork && cls === 'reserved' && no >= 11 && row > rows / 3 && row <= (2 * rows) / 3)) f.push('quietZone');
        if (row === 1) f.push('tableRow');
        if (sWork) f.push('s-work');
        let w = window ? 1.2 : aisle ? 1 : 0.55;
        if (row <= 1 || row === rows) w *= 0.85;
        if (letter === fujiLetter && weekend) w *= 1.1;
        const isTaken = rng() < carLf * w;
        if (isTaken) taken++;
        seats.push({ id: `${no}-${row}${letter}`, car: no, row, letter, cls, taken: isTaken, features: f });
      }
    }
    /** @type {Car} */
    const car = { no, cls, rows, letters, seats, occupancy: Math.round((taken / seats.length) * 100) / 100 };
    if (sWork) car.note = 'S Work car: calls and laptops welcome';
    else if (green) car.note = 'Green car';
    else if (cls === 'nonreserved') car.note = 'Non-reserved';
    cars.push(car);
  }
  return cars;
}

/** Contiguous candidate seat blocks for a party of n in one car. @param {Car} car @param {number} n */
function blocks(car, n) {
  const sides = car.letters.length === 5 ? [['A', 'B', 'C'], ['D', 'E']] : [['A', 'B'], ['C', 'D']];
  /** @type {{ seats: string[], kind: 'row'|'facing'|'across'|'rows' }[]} */
  const out = [];
  const id = (row, l) => `${car.no}-${row}${l}`;
  for (let row = 1; row <= car.rows; row++) {
    for (const side of sides) {
      for (let s = 0; s + n <= side.length; s++) out.push({ seats: side.slice(s, s + n).map((l) => id(row, l)), kind: 'row' });
    }
    if (n > 1 && n <= car.letters.length) {
      for (let s = 0; s + n <= car.letters.length; s++) {
        const seg = car.letters.slice(s, s + n);
        const crosses = !sides.some((side) => seg.every((l) => side.includes(l)));
        if (crosses) out.push({ seats: seg.map((l) => id(row, l)), kind: 'across' });
      }
    }
    if (n % 2 === 0 && n >= 4 && row < car.rows) {
      for (const side of sides) {
        const half = n / 2;
        for (let s = 0; s + half <= side.length; s++) {
          const seg = side.slice(s, s + half);
          out.push({ seats: [...seg.map((l) => id(row, l)), ...seg.map((l) => id(row + 1, l))], kind: 'facing' });
        }
      }
    }
    if (n > car.letters.length) {
      const need = Math.ceil(n / car.letters.length);
      if (row + need - 1 <= car.rows) {
        const seats = [];
        for (let r = row; r < row + need; r++) for (const l of car.letters) seats.push(id(r, l));
        out.push({ seats: seats.slice(0, n), kind: 'rows' });
      }
    }
  }
  return out;
}

/**
 * Rank free seat groups for a party.
 * @param {Car[]} cars
 * @param {{ window?: boolean, aisle?: boolean, fuji?: boolean, oversized?: boolean, quiet?: boolean,
 *   nearExitAt?: string, cls?: SeatClass, work?: boolean }} prefs
 * @param {{ fromId?: string, toId?: string, together?: number, limit?: number }} [opts]
 * @returns {Recommendation[]}
 */
export function recommendSeats(cars, prefs = {}, { together = 1, limit = 5 } = {}) {
  const cls = prefs.cls ?? 'reserved';
  if (cls === 'nonreserved' || cls === 'gran') return [];
  const n = Math.max(1, Math.min(12, together));
  const exit = prefs.nearExitAt ? primaryExit(prefs.nearExitAt) : null;
  /** @type {Recommendation[]} */
  const recs = [];
  for (const car of cars) {
    if (car.cls !== cls) continue;
    const byId = new Map(car.seats.map((s) => [s.id, s]));
    for (const b of blocks(car, n)) {
      const seats = b.seats.map((sid) => byId.get(sid));
      if (seats.some((s) => !s || s.taken)) continue;
      const has = (/** @type {SeatFeature} */ f) => seats.some((s) => s?.features.includes(f));
      const all = (/** @type {SeatFeature} */ f) => seats.every((s) => s?.features.includes(f));
      let score = 10;
      const reasons = [];
      if (prefs.fuji && has('fuji')) { score += 5; reasons.push('fuji'); }
      if (prefs.window && has('window')) { score += 3; reasons.push('window'); }
      if (prefs.aisle && has('aisle')) { score += 2; reasons.push('aisle'); }
      if (prefs.oversized && has('oversized')) { score += 4; reasons.push('oversized'); }
      if (prefs.quiet && all('quietZone')) { score += 2; reasons.push('quiet'); }
      if (exit) {
        const d = Math.abs(car.no - exit.car);
        if (d <= 1) { score += 3 - d; reasons.push(`near-exit:${prefs.nearExitAt}`); }
      }
      if (n > 1) {
        if (b.kind === 'row' || b.kind === 'facing') { score += 2; reasons.push('together'); }
        else if (b.kind === 'across') score -= 1;
      }
      if (n === 1 && has('middle')) score -= 2;
      if (has('nearDoor') && !(prefs.oversized && has('oversized'))) score -= 0.5;
      if (has('s-work') && !prefs.work) score -= 0.5;
      if (prefs.work && has('s-work')) { score += 2; reasons.push('s-work'); }
      score += (1 - car.occupancy) * 1.5; // emptier car feels calmer
      recs.push({ seatIds: b.seats, score: Math.round(score * 100) / 100, reasons, car: car.no });
    }
  }
  recs.sort((a, b) => b.score - a.score || (a.seatIds[0] < b.seatIds[0] ? -1 : 1));
  return recs.slice(0, limit);
}

/** Free seats of a class (count). @param {Car[]} cars @param {SeatClass} cls */
export function freeSeats(cars, cls) {
  let n = 0;
  for (const c of cars) if (c.cls === cls) for (const s of c.seats) if (!s.taken) n++;
  return n;
}
