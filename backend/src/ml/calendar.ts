import { jst } from "./time.js";

/**
 * Japanese national holidays 2026-2030 (Act on National Holidays, cabinet office list), computed from
 * the rules plus the published equinox dates, with substitute holidays (振替休日: a holiday on Sunday
 * moves to the next non-holiday) and citizens' holidays (国民の休日: a day between two holidays).
 */
const EQUINOX: Record<number, { spring: number; autumn: number }> = {
  2026: { spring: 20, autumn: 23 },
  2027: { spring: 21, autumn: 23 },
  2028: { spring: 20, autumn: 22 },
  2029: { spring: 20, autumn: 23 },
  2030: { spring: 20, autumn: 23 },
};
export const HOLIDAY_YEARS = Object.keys(EQUINOX).map(Number);

const key = (y: number, m: number, d: number) => `${y}-${String(m).padStart(2, "0")}-${String(d).padStart(2, "0")}`;
const weekday = (y: number, m: number, d: number) => new Date(Date.UTC(y, m - 1, d)).getUTCDay();
/** n-th Monday of a month. */
const nthMonday = (y: number, m: number, n: number) => {
  const first = weekday(y, m, 1);
  return 1 + ((8 - first) % 7) + (n - 1) * 7;
};

function holidaysOf(y: number): Set<string> {
  const eq = EQUINOX[y];
  if (!eq) return new Set();
  const base: [number, number][] = [
    [1, 1], [1, nthMonday(y, 1, 2)], [2, 11], [2, 23], [3, eq.spring], [4, 29], [5, 3], [5, 4], [5, 5],
    [7, nthMonday(y, 7, 3)], [8, 11], [9, nthMonday(y, 9, 3)], [9, eq.autumn], [10, nthMonday(y, 10, 2)], [11, 3], [11, 23],
  ];
  const set = new Set(base.map(([m, d]) => key(y, m, d)));
  // Citizens' holiday: a non-Sunday weekday sandwiched between two holidays.
  for (const [m, d] of base) {
    const next = new Date(Date.UTC(y, m - 1, d + 2));
    const mid = new Date(Date.UTC(y, m - 1, d + 1));
    const nk = key(next.getUTCFullYear(), next.getUTCMonth() + 1, next.getUTCDate());
    const mk = key(mid.getUTCFullYear(), mid.getUTCMonth() + 1, mid.getUTCDate());
    if (set.has(nk) && !set.has(mk) && mid.getUTCDay() !== 0) set.add(mk);
  }
  // Substitute holidays.
  for (const [m, d] of base) {
    if (weekday(y, m, d) !== 0) continue;
    let k = 1;
    for (;;) {
      const t = new Date(Date.UTC(y, m - 1, d + k));
      const kk = key(t.getUTCFullYear(), t.getUTCMonth() + 1, t.getUTCDate());
      if (!set.has(kk)) {
        set.add(kk);
        break;
      }
      k++;
    }
  }
  return set;
}

const HOLIDAYS = new Set<string>(HOLIDAY_YEARS.flatMap((y) => [...holidaysOf(y)]));

/** "YYYY-MM-DD" (Japan date) is a national holiday. */
export function isHolidayDate(date: string): boolean {
  return HOLIDAYS.has(date);
}

/** Japan date of t is a national holiday. */
export function isHoliday(t: Date | number): boolean {
  return HOLIDAYS.has(jst(t).date);
}

/** The next Japan day is a holiday or a weekend day, and today is a working day. */
export function isHolidayEve(t: Date | number): boolean {
  const ms = typeof t === "number" ? t : t.getTime();
  const today = jst(ms);
  const tomorrow = jst(ms + 24 * 60 * 60_000);
  const todayOff = today.weekday === 0 || today.weekday === 6 || isHolidayDate(today.date);
  const tomorrowOff = tomorrow.weekday === 0 || tomorrow.weekday === 6 || isHolidayDate(tomorrow.date);
  return !todayOff && tomorrowOff;
}

/** Peak travel: New Year (12/28-1/4), Golden Week (4/29-5/6), Obon (8/10-8/17). */
export function isPeakTravel(t: Date | number): boolean {
  const { month: m, day: d } = jst(t);
  if ((m === 12 && d >= 28) || (m === 1 && d <= 4)) return true;
  if ((m === 4 && d >= 29) || (m === 5 && d <= 6)) return true;
  return m === 8 && d >= 10 && d <= 17;
}
