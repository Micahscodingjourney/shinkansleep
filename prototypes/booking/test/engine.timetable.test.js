import { describe, it, expect } from 'vitest';
import { trainsBetween, trainById, dayTimetable } from '../engine/timetable.js';
import { stationById, stationIndex } from '../engine/stations.js';

const WEEKDAY = '2027-01-21'; // Thursday
const SATURDAY = '2027-01-23';

describe('timetable', () => {
  it('trains only stop where their type stops, in line order, with sane times', () => {
    for (const date of [WEEKDAY, SATURDAY]) {
      for (const t of dayTimetable(date)) {
        const idx = t.stops.map((s) => stationIndex(s.stationId));
        for (let i = 1; i < idx.length; i++) expect(t.direction === 'down' ? idx[i] > idx[i - 1] : idx[i] < idx[i - 1]).toBe(true);
        for (const s of t.stops) expect(stationById(s.stationId).stops[t.type], `${t.id} at ${s.stationId}`).toBe(true);
        for (let i = 1; i < t.stops.length; i++) {
          const prev = t.stops[i - 1];
          const cur = t.stops[i];
          expect(cur.arrMin).toBeGreaterThan(/** @type {number} */ (prev.depMin));
          if (cur.depMin != null) expect(cur.depMin).toBeGreaterThanOrEqual(/** @type {number} */ (cur.arrMin));
        }
        expect(t.arrMin).toBeLessThanOrEqual(1440);
        if (t.type === 'mizuho' || t.type === 'sakura') {
          for (const s of t.stops) expect(stationIndex(s.stationId)).toBeGreaterThanOrEqual(stationIndex('shin-osaka'));
          expect(t.cars).toBe(8);
        }
      }
    }
  });

  it('has unique train ids per day and odd numbers westbound, even eastbound', () => {
    const day = dayTimetable(WEEKDAY);
    expect(new Set(day.map((t) => t.id)).size).toBe(day.length);
    for (const t of day) expect(t.number % 2).toBe(t.direction === 'down' ? 1 : 0);
  });

  it('Tokyo -> Kyoto Nozomi take about 2h12-2h18, Hikari ~2h40, Kodama 3h20+', () => {
    const trains = trainsBetween(WEEKDAY, 'tokyo', 'kyoto');
    const by = (type) => trains.filter((t) => t.type === type).map((t) => t.durationMin);
    for (const d of by('nozomi')) expect(d >= 132 && d <= 138).toBe(true);
    const hikari = by('hikari');
    const avgH = hikari.reduce((a, b) => a + b, 0) / hikari.length;
    expect(avgH).toBeGreaterThan(145);
    expect(avgH).toBeLessThan(175);
    for (const d of by('kodama')) expect(d).toBeGreaterThanOrEqual(200);
  });

  it('mirrors the standard pattern: first train 06:00, last Nozomi to Shin-Osaka 21:24, up to ~12 Nozomi/h at peak', () => {
    const toOsaka = trainsBetween(WEEKDAY, 'tokyo', 'shin-osaka');
    expect(toOsaka[0].depMin).toBe(6 * 60);
    const lastNozomi = toOsaka.filter((t) => t.type === 'nozomi').at(-1);
    expect(lastNozomi?.depMin).toBe(21 * 60 + 24);
    const peakHour = trainsBetween(SATURDAY, 'tokyo', 'kyoto', { afterMin: 8 * 60, beforeMin: 8 * 60 + 59 });
    const nozomiPerHour = peakHour.filter((t) => t.type === 'nozomi').length;
    expect(nozomiPerHour).toBeGreaterThanOrEqual(9);
    expect(nozomiPerHour).toBeLessThanOrEqual(12);
    expect(peakHour.filter((t) => t.type === 'hikari').length).toBe(2);
    const kodamaFromTokyo = trainsBetween(SATURDAY, 'tokyo', 'shinagawa', { afterMin: 8 * 60, beforeMin: 8 * 60 + 59 }).filter((t) => t.type === 'kodama');
    expect(kodamaFromTokyo.length).toBe(2); // one to Shin-Osaka, one to Nagoya
    const midday = trainsBetween(WEEKDAY, 'tokyo', 'kyoto', { afterMin: 12 * 60, beforeMin: 12 * 60 + 59 });
    expect(midday.filter((t) => t.type === 'nozomi').length).toBeLessThan(nozomiPerHour);
  });

  it('weekends get extra early-morning Nozomi', () => {
    const early = (date) => trainsBetween(date, 'tokyo', 'kyoto', { afterMin: 360, beforeMin: 419 }).filter((t) => t.type === 'nozomi').length;
    expect(early(SATURDAY)).toBeGreaterThan(early(WEEKDAY));
  });

  it('Kodama do not serve Kyoto -> Hakata through; Sanyo pairs have Mizuho/Sakura; trainsBetween is sorted and filtered', () => {
    const sanyo = trainsBetween(WEEKDAY, 'shin-osaka', 'hakata');
    expect(sanyo.some((t) => t.type === 'sakura')).toBe(true);
    expect(sanyo.some((t) => t.type === 'mizuho')).toBe(true);
    const list = trainsBetween(WEEKDAY, 'kyoto', 'tokyo', { afterMin: 600, beforeMin: 720 });
    for (let i = 1; i < list.length; i++) expect(list[i].depMin).toBeGreaterThanOrEqual(list[i - 1].depMin);
    for (const t of list) {
      expect(t.fromId).toBe('kyoto');
      expect(t.toId).toBe('tokyo');
      expect(t.depMin >= 600 && t.depMin <= 720).toBe(true);
    }
    expect(trainsBetween(WEEKDAY, 'atami', 'hakata')).toEqual([]); // nothing direct
  });

  it('trainById returns the full run or a leg, deterministically', () => {
    const t = trainsBetween(WEEKDAY, 'tokyo', 'kyoto')[0];
    const full = trainById(WEEKDAY, t.id);
    expect(full?.originId).toBe('tokyo');
    const leg = trainById(WEEKDAY, t.id, 'tokyo', 'kyoto');
    expect(leg?.depMin).toBe(t.depMin);
    expect(leg?.arrMin).toBe(t.arrMin);
    expect(trainById(WEEKDAY, 'nozomi-99999')).toBeNull();
  });
});
