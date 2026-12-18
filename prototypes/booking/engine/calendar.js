/**
 * Fare season calendar (additive helper; `season` is re-exported from fares.js as in CONTRACT).
 *
 * Since April 2023 JR Central/West/East use four seasons for reserved-seat express fees:
 * 最繁忙期 peakest +400, 繁忙期 peak +200, 通常期 regular, 閑散期 off-peak -200 (non-reserved and
 * Green are not seasonal). Figures: https://tabiris.com/archives/shinkansen-tokyo-kyoto2026/ and
 * https://jr-shinkansen.net/articles/fare-tokaido/ (both 2026, "閑散期200円引き/繁忙期200円増し/最繁忙期400円増し").
 *
 * MODEL: JR publishes a day-by-day calendar each year; we approximate it with rules:
 * - peakest: Dec 28-Jan 6 (New Year), Apr 28-May 6 (Golden Week), Aug 8-18 (Obon)
 * - peak: Mar 20-Apr 5 (spring break), Jul 20-Aug 31 (summer), Dec 20-27, and every day of a
 *   holiday-extended weekend (3+ consecutive days off, e.g. Silver Week)
 * - off-peak: Mon-Thu working days in Jan 9-Feb, June, September and Nov 1-Dec 19
 * - regular: everything else
 */
import { addDays, isWeekendOrHoliday, weekday } from './time.js';

/** @typedef {'offpeak'|'regular'|'peak'|'peakest'} Season */

/** @param {string} date */
const md = (date) => date.slice(5);
/** @param {string} x @param {string} a @param {string} b inclusive MM-DD range */
const inRange = (x, a, b) => (a <= b ? x >= a && x <= b : x >= a || x <= b);

/** Length of the run of consecutive days off containing `date` (0 if a working day). @param {string} date */
export function daysOffRun(date) {
  if (!isWeekendOrHoliday(date)) return 0;
  let n = 1;
  for (let d = addDays(date, -1); isWeekendOrHoliday(d) && n < 10; d = addDays(d, -1)) n++;
  for (let d = addDays(date, 1); isWeekendOrHoliday(d) && n < 10; d = addDays(d, 1)) n++;
  return n;
}

/**
 * @param {string} date YYYY-MM-DD
 * @returns {Season}
 */
export function season(date) {
  const x = md(date);
  if (inRange(x, '12-28', '01-06') || inRange(x, '04-28', '05-06') || inRange(x, '08-08', '08-18')) return 'peakest';
  if (inRange(x, '03-20', '04-05') || inRange(x, '07-20', '08-31') || inRange(x, '12-20', '12-27')) return 'peak';
  if (daysOffRun(date) >= 3) return 'peak';
  const w = weekday(date);
  const workingMonThu = w >= 1 && w <= 4 && !isWeekendOrHoliday(date);
  const quietMonth = inRange(x, '01-09', '02-29') || inRange(x, '06-01', '06-30') || inRange(x, '09-01', '09-30') || inRange(x, '11-01', '12-19');
  if (workingMonThu && quietMonth) return 'offpeak';
  return 'regular';
}

/** Reserved-seat express fee adjustment for the season (yen, adult). @param {Season} s */
export function seasonAdjustment(s) {
  return { offpeak: -200, regular: 0, peak: 200, peakest: 400 }[s];
}
