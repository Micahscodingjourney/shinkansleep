import { describe, it, expect } from 'vitest';
import { seatMap, recommendSeats, fujiSide, loadFactor, freeSeats } from '../engine/seats.js';
import { trainsBetween } from '../engine/timetable.js';

const SAT = '2027-01-23';
const nozomiAt = (date, from, to, h) => trainsBetween(date, from, to).find((t) => t.type === 'nozomi' && t.depMin >= h * 60);

describe('fuji side', () => {
  it('is E going west and A going east, only when passing Mishima-Shin-Fuji', () => {
    expect(fujiSide('tokyo', 'kyoto')).toBe('E');
    expect(fujiSide('kyoto', 'tokyo')).toBe('A');
    expect(fujiSide('shinagawa', 'nagoya')).toBe('E');
    expect(fujiSide('nagoya', 'shin-osaka')).toBeNull();
    expect(fujiSide('tokyo', 'odawara')).toBeNull();
  });
});

describe('seat map', () => {
  const train = nozomiAt(SAT, 'tokyo', 'kyoto', 9);
  const cars = seatMap(train, SAT);
  it('is a 16-car N700S layout: 1-3 non-reserved, 8-10 Green 2+2, 3+2 elsewhere, car 7 S Work', () => {
    expect(cars.length).toBe(16);
    expect(cars.filter((c) => c.cls === 'nonreserved').map((c) => c.no)).toEqual([1, 2, 3]);
    expect(cars.filter((c) => c.cls === 'green').map((c) => c.no)).toEqual([8, 9, 10]);
    expect(cars[8].letters).toEqual(['A', 'B', 'C', 'D']);
    expect(cars[4].letters).toEqual(['A', 'B', 'C', 'D', 'E']);
    expect(cars[6].seats.every((s) => s.features.includes('s-work'))).toBe(true);
    const total = cars.reduce((n, c) => n + c.seats.length, 0);
    expect(total).toBeGreaterThan(1250);
    expect(total).toBeLessThan(1400);
  });
  it('marks last-row oversized seats, Fuji-side windows and seat ids', () => {
    const c5 = cars[4];
    expect(c5.seats.filter((s) => s.row === c5.rows).every((s) => s.features.includes('oversized'))).toBe(true);
    const fuji = c5.seats.filter((s) => s.features.includes('fuji'));
    expect(fuji.length).toBe(c5.rows);
    expect(fuji.every((s) => s.letter === 'E')).toBe(true);
    expect(cars[8].seats.filter((s) => s.features.includes('fuji')).every((s) => s.letter === 'D')).toBe(true);
    expect(c5.seats[0].id).toBe('5-1A');
  });
  it('is deterministic', () => {
    expect(seatMap(train, SAT)).toEqual(cars);
  });
  it('occupancy is believable: Friday evening and Saturday morning busier than weekday midday', () => {
    const tueNoon = nozomiAt('2027-01-19', 'tokyo', 'kyoto', 12);
    const friEve = nozomiAt('2027-01-22', 'tokyo', 'kyoto', 18);
    const satMorning = nozomiAt(SAT, 'tokyo', 'kyoto', 8);
    expect(loadFactor(friEve, '2027-01-22')).toBeGreaterThan(loadFactor(tueNoon, '2027-01-19') + 0.2);
    expect(loadFactor(satMorning, SAT)).toBeGreaterThan(loadFactor(tueNoon, '2027-01-19') + 0.2);
    const kodama = trainsBetween(SAT, 'tokyo', 'kyoto').find((t) => t.type === 'kodama' && t.depMin >= 8 * 60);
    expect(loadFactor(kodama, SAT)).toBeLessThan(loadFactor(satMorning, SAT));
    const busy = seatMap(friEve, '2027-01-22');
    const quiet = seatMap(tueNoon, '2027-01-19');
    expect(freeSeats(busy, 'reserved')).toBeLessThan(freeSeats(quiet, 'reserved'));
  });
  it('8-car Sakura has 2+2 reserved cars and a Green car', () => {
    const sakura = trainsBetween(SAT, 'shin-osaka', 'hakata').find((t) => t.type === 'sakura');
    const c = seatMap(sakura, SAT);
    expect(c.length).toBe(8);
    expect(c.find((x) => x.no === 5)?.letters).toEqual(['A', 'B', 'C', 'D']);
    expect(c.find((x) => x.no === 6)?.cls).toBe('green');
  });
});

describe('recommendSeats', () => {
  const train = nozomiAt('2027-01-19', 'tokyo', 'kyoto', 12);
  const cars = seatMap(train, '2027-01-19');
  it('puts a single traveller who wants Fuji in a free E window seat', () => {
    const [best] = recommendSeats(cars, { fuji: true }, { fromId: 'tokyo', toId: 'kyoto' });
    expect(best.reasons).toContain('fuji');
    expect(best.seatIds[0]).toMatch(/E$/);
  });
  it('keeps two people together on the same row, never on taken seats', () => {
    const recs = recommendSeats(cars, { fuji: true, window: true }, { together: 2 });
    const taken = new Set(cars.flatMap((c) => c.seats.filter((s) => s.taken).map((s) => s.id)));
    for (const r of recs) {
      expect(r.seatIds.length).toBe(2);
      for (const id of r.seatIds) expect(taken.has(id)).toBe(false);
    }
    const [a, b] = recs[0].seatIds;
    expect(a.split(/[A-E]$/)[0]).toBe(b.split(/[A-E]$/)[0]);
    expect(recs[0].reasons).toContain('together');
    expect(recs[0].reasons).toContain('fuji');
  });
  it('seats four as 2+2 facing rows or one row; honours oversized, near-exit and Green', () => {
    const four = recommendSeats(cars, {}, { together: 4 })[0];
    expect(four.seatIds.length).toBe(4);
    const big = recommendSeats(cars, { oversized: true }, {})[0];
    expect(big.reasons).toContain('oversized');
    const exit = recommendSeats(cars, { nearExitAt: 'kyoto' }, {})[0];
    expect(exit.reasons).toContain('near-exit:kyoto');
    const green = recommendSeats(cars, { cls: 'green', fuji: true }, {})[0];
    expect(green.seatIds[0]).toMatch(/^(8|9|10)-\d+D$/);
    expect(recommendSeats(cars, { cls: 'nonreserved' }, {})).toEqual([]);
  });
});
