import { describe, it, expect } from 'vitest';
import { fmt, fmtDuration, parseHHMM, addDays, weekday, daysBetween, oneMonthBefore, isHoliday } from '../engine/time.js';
import { seeded, hashString } from '../engine/rng.js';
import { season, seasonAdjustment } from '../engine/calendar.js';

describe('time', () => {
  it('formats minutes as HH:MM, wrapping past midnight', () => {
    expect(fmt(365)).toBe('06:05');
    expect(fmt(0)).toBe('00:00');
    expect(fmt(1440 + 70)).toBe('01:10');
    expect(fmtDuration(134)).toBe('2h14');
    expect(fmtDuration(45)).toBe('45m');
  });
  it('parses times in several notations', () => {
    expect(parseHHMM('6:05')).toBe(365);
    expect(parseHHMM('06:05')).toBe(365);
    expect(parseHHMM('0605')).toBe(365);
    expect(parseHHMM('6時5分')).toBe(365);
    expect(parseHHMM('７時')).toBe(420);
    expect(parseHHMM('25:10')).toBe(25 * 60 + 10);
    expect(parseHHMM('31:00')).toBeNull();
    expect(parseHHMM('soon')).toBeNull();
  });
  it('does date arithmetic without time zones', () => {
    expect(addDays('2026-12-31', 1)).toBe('2027-01-01');
    expect(addDays('2027-03-01', -1)).toBe('2027-02-28');
    expect(weekday('2027-01-23')).toBe(6); // Saturday
    expect(weekday('2026-12-17')).toBe(4); // Thursday
    expect(daysBetween('2026-12-17', '2027-01-23')).toBe(37);
    expect(oneMonthBefore('2027-03-31')).toBe('2027-02-28');
    expect(isHoliday('2027-01-11')).toBe(true);
  });
});

describe('rng', () => {
  it('is deterministic per seed and differs between seeds', () => {
    const a = seeded('x');
    const b = seeded('x');
    const seqA = [a(), a(), a()];
    expect([b(), b(), b()]).toEqual(seqA);
    expect(seeded('y')()).not.toBe(seqA[0]);
    for (const v of seqA) expect(v >= 0 && v < 1).toBe(true);
    expect(hashString('abc')).toBe(hashString('abc'));
  });
});

describe('season calendar', () => {
  it('classifies the four JR seasons', () => {
    expect(season('2026-12-30')).toBe('peakest'); // New Year
    expect(season('2027-05-03')).toBe('peakest'); // Golden Week
    expect(season('2027-03-25')).toBe('peak'); // spring break
    expect(season('2027-01-09')).toBe('peak'); // Sat of a 3-day weekend (Mon 11th is a holiday)
    expect(season('2027-01-21')).toBe('offpeak'); // quiet Thursday in January
    expect(season('2027-01-23')).toBe('regular'); // ordinary Saturday
    expect(seasonAdjustment('peakest')).toBe(400);
    expect(seasonAdjustment('offpeak')).toBe(-200);
  });
});
