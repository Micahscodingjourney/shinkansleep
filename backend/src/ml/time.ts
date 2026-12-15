/** Japan has no DST: JST = UTC+9 all year. */
export const JST_OFFSET_MS = 9 * 60 * 60_000;
export const MIN_MS = 60_000;
export const HOUR_MS = 60 * MIN_MS;
export const DAY_MS = 24 * HOUR_MS;

export interface JstParts {
  year: number;
  month: number; // 1-12
  day: number;
  hour: number;
  minute: number;
  /** 0 = Sunday. */
  weekday: number;
  /** Fractional hour of day, 0..24. */
  hourFloat: number;
  /** "YYYY-MM-DD" in Japan. */
  date: string;
}

export function jst(t: Date | number): JstParts {
  const d = new Date((typeof t === "number" ? t : t.getTime()) + JST_OFFSET_MS);
  const year = d.getUTCFullYear();
  const month = d.getUTCMonth() + 1;
  const day = d.getUTCDate();
  const hour = d.getUTCHours();
  const minute = d.getUTCMinutes();
  return {
    year, month, day, hour, minute,
    weekday: d.getUTCDay(),
    hourFloat: hour + minute / 60,
    date: `${year}-${String(month).padStart(2, "0")}-${String(day).padStart(2, "0")}`,
  };
}

/** UTC instant of a Japan wall-clock time. */
export function fromJst(year: number, month: number, day: number, hour = 0, minute = 0): Date {
  return new Date(Date.UTC(year, month - 1, day, hour, minute) - JST_OFFSET_MS);
}

/** Midnight JST (as a UTC instant) of the Japan date containing t. */
export function jstMidnight(t: Date | number): Date {
  const p = jst(t);
  return fromJst(p.year, p.month, p.day);
}
