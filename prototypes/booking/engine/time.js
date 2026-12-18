/**
 * Time helpers. Convention (see CONTRACT.md): a `date` is a Japan-local "YYYY-MM-DD" string and a
 * time is integer minutes since 00:00 of that date (values >= 1440 mean "after midnight").
 * Pure string/integer arithmetic on UTC dates so results never depend on the host time zone.
 */

/** @param {number} n */
const pad2 = (n) => String(n).padStart(2, '0');

/**
 * Minutes since midnight -> "HH:MM" (wraps modulo 1440, zero padded).
 * @param {number} min
 * @returns {string}
 */
export function fmt(min) {
  const m = ((Math.round(min) % 1440) + 1440) % 1440;
  return `${pad2(Math.floor(m / 60))}:${pad2(m % 60)}`;
}

/**
 * Duration in minutes -> "2h14" (or "45m" below an hour).
 * @param {number} min
 */
export function fmtDuration(min) {
  const m = Math.round(min);
  if (m < 60) return `${m}m`;
  return `${Math.floor(m / 60)}h${pad2(m % 60)}`;
}

/**
 * "6:05", "06:05", "0605", "6時5分", "6時" -> minutes. Returns null when not a valid time.
 * Hours up to 29 are accepted (Japanese timetables write 25:10 for 01:10 next day).
 * @param {string} s
 * @returns {number|null}
 */
export function parseHHMM(s) {
  if (typeof s !== 'string') return null;
  const t = s.trim().replace(/[０-９：]/g, (c) => String.fromCharCode(c.charCodeAt(0) - 0xfee0));
  let m = /^(\d{1,2})[:時](\d{1,2})?分?$/.exec(t) || /^(\d{2})(\d{2})$/.exec(t);
  if (!m) return null;
  const h = Number(m[1]);
  const mi = m[2] === undefined ? 0 : Number(m[2]);
  if (h > 29 || mi > 59) return null;
  return h * 60 + mi;
}

/** @param {string} date */
function toUTC(date) {
  const [y, m, d] = date.split('-').map(Number);
  return Date.UTC(y, m - 1, d);
}

/** @param {number} ms */
function fromUTC(ms) {
  const d = new Date(ms);
  return `${d.getUTCFullYear()}-${pad2(d.getUTCMonth() + 1)}-${pad2(d.getUTCDate())}`;
}

/**
 * @param {string} date YYYY-MM-DD
 * @param {number} n days (may be negative)
 * @returns {string}
 */
export function addDays(date, n) {
  return fromUTC(toUTC(date) + n * 86400000);
}

/**
 * @param {string} date
 * @returns {number} 0 = Sunday .. 6 = Saturday
 */
export function weekday(date) {
  return new Date(toUTC(date)).getUTCDay();
}

/**
 * Whole days from `a` to `b` (b - a).
 * @param {string} a
 * @param {string} b
 */
export function daysBetween(a, b) {
  return Math.round((toUTC(b) - toUTC(a)) / 86400000);
}

/**
 * Same day-of-month one calendar month earlier (clamped), used for "on sale one month before".
 * @param {string} date
 */
export function oneMonthBefore(date) {
  const [y, m, d] = date.split('-').map(Number);
  const py = m === 1 ? y - 1 : y;
  const pm = m === 1 ? 12 : m - 1;
  const last = new Date(Date.UTC(py, pm, 0)).getUTCDate();
  return `${py}-${pad2(pm)}-${pad2(Math.min(d, last))}`;
}

/**
 * Japanese national holidays 2026-2027 (incl. substitute and "citizens'" holidays).
 * Source: Cabinet Office list, https://www8.cao.go.jp/chosei/shukujitsu/gaiyou.html
 */
const HOLIDAYS = new Set([
  '2026-01-01', '2026-01-12', '2026-02-11', '2026-02-23', '2026-03-20', '2026-04-29',
  '2026-05-03', '2026-05-04', '2026-05-05', '2026-05-06', '2026-07-20', '2026-08-11',
  '2026-09-21', '2026-09-22', '2026-09-23', '2026-10-12', '2026-11-03', '2026-11-23',
  '2027-01-01', '2027-01-11', '2027-02-11', '2027-02-23', '2027-03-21', '2027-03-22',
  '2027-04-29', '2027-05-03', '2027-05-04', '2027-05-05', '2027-07-19', '2027-08-11',
  '2027-09-20', '2027-09-23', '2027-10-11', '2027-11-03', '2027-11-23',
]);

/** @param {string} date */
export function isHoliday(date) {
  return HOLIDAYS.has(date);
}

/** Saturday, Sunday or national holiday. @param {string} date */
export function isWeekendOrHoliday(date) {
  const w = weekday(date);
  return w === 0 || w === 6 || HOLIDAYS.has(date);
}
