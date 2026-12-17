/**
 * Delay-risk prior for a Shinkansen leg. MODEL, deterministic.
 *
 * Base rate: the Tokaido Shinkansen's average delay per train is under a minute a year including
 * disasters (JR Central reports ~0.6-1.6 min in recent fiscal years, see RESEARCH.md / JR Central
 * company profile https://global.jr-central.co.jp/en/company/ ). We turn that into tail probabilities:
 * P(arrive 10+ min late) ~ 2% on an ordinary day, P(30+) ~ 0.6%.
 * Boosts (multipliers on the tail) for known weak spots:
 * - heavy rain: rainfall regulation between Atami and Hamamatsu (Fuji River / Oi River section)
 * - snow: Sekigahara speed restrictions between Gifu-Hashima and Maibara
 * - typhoon: line-wide suspensions possible
 * - late evening departures inherit knock-on delays; long through trains from Hakata carry Sanyo delays
 * - holidays/peak days: crowding at doors stretches dwell times
 */
import { stationIndex } from './stations.js';
import { season } from './calendar.js';

/**
 * @typedef {'clear'|'rain'|'heavy-rain'|'snow'|'typhoon'} Weather
 * @typedef {{ p10: number, p30: number, expectedMin: number, factors: { code: string, effect: number }[] }} Risk
 * @typedef {import('./timetable.js').Train} Train
 */

/** Does the leg cover any part of the [a, b] station section? */
function covers(train, a, b) {
  const lo = Math.min(stationIndex(train.fromId), stationIndex(train.toId));
  const hi = Math.max(stationIndex(train.fromId), stationIndex(train.toId));
  return lo < stationIndex(b) && hi > stationIndex(a);
}

const r3 = (/** @type {number} */ x) => Math.round(x * 1000) / 1000;

/**
 * @param {Train} train leg (fromId/toId are the passenger's stations)
 * @param {string} date
 * @param {{ weather?: Weather }} [opts]
 * @returns {Risk}
 */
export function delayRisk(train, date, { weather = 'clear' } = {}) {
  const sanyo = stationIndex(train.toId) > stationIndex('shin-osaka') || stationIndex(train.fromId) > stationIndex('shin-osaka');
  let p10 = sanyo ? 0.025 : 0.02;
  let tail = 0.3; // P(30+) / P(10+)
  let expected = sanyo ? 0.9 : 0.7;
  /** @type {{ code: string, effect: number }[]} */
  const factors = [{ code: sanyo ? 'base:sanyo' : 'base:tokaido', effect: 1 }];
  const boost = (code, mult, extraMin, tailTo) => {
    p10 *= mult;
    expected += extraMin;
    if (tailTo !== undefined) tail = Math.max(tail, tailTo);
    factors.push({ code, effect: mult });
  };
  if (weather === 'rain') boost('weather:rain', 1.4, 0.5);
  if (weather === 'heavy-rain') {
    if (covers(train, 'atami', 'hamamatsu')) boost('heavy-rain:shizuoka-section', 6, 12, 0.5);
    else boost('weather:heavy-rain', 2.5, 4, 0.4);
  }
  if (weather === 'snow') {
    if (covers(train, 'gifu-hashima', 'maibara')) boost('snow:sekigahara', 8, 15, 0.45);
    else boost('weather:snow', 1.5, 1);
  }
  if (weather === 'typhoon') boost('weather:typhoon', 15, 40, 0.65);
  if (train.depMin >= 20 * 60) boost('late-evening', 1.3, 0.4);
  if (train.originId === 'hakata' && !sanyo) boost('through-train-from-hakata', 1.3, 0.4);
  const s = season(date);
  if (s === 'peak' || s === 'peakest') boost(`season:${s}`, s === 'peakest' ? 1.4 : 1.2, 0.3);
  p10 = Math.min(0.95, p10);
  return { p10: r3(p10), p30: r3(Math.min(p10, p10 * tail)), expectedMin: Math.round(expected * 10) / 10, factors };
}

/**
 * Probability the train arrives after `deadlineMin` given scheduled arrival `arrMin`.
 * Survival curve P(delay > x) interpolated log-linearly through (0, p0), (10, p10), (30, p30), (120, p30/5).
 * @param {number} arrMin
 * @param {number} deadlineMin
 * @param {Risk} risk
 */
export function missProbability(arrMin, deadlineMin, risk) {
  const slack = deadlineMin - arrMin;
  if (slack < 0) return 1;
  const p0 = Math.min(0.6, risk.p10 * 4);
  const pts = [[0, p0], [10, risk.p10], [30, risk.p30], [120, risk.p30 / 5], [360, risk.p30 / 50]];
  for (let i = 1; i < pts.length; i++) {
    const [x0, y0] = pts[i - 1];
    const [x1, y1] = pts[i];
    if (slack <= x1) {
      const t = (slack - x0) / (x1 - x0);
      return r3(Math.exp(Math.log(Math.max(y0, 1e-6)) * (1 - t) + Math.log(Math.max(y1, 1e-6)) * t));
    }
  }
  return r3(pts[pts.length - 1][1]);
}
