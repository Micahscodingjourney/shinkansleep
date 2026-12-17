// Cross-check the engine against the research agent's published/derived fare anchors.
import { describe, it, expect } from 'vitest';
import { readFileSync } from 'node:fs';
import { quote } from '../engine/fares.js';
import { trainsBetween } from '../engine/timetable.js';
import { addDays } from '../engine/time.js';

const anchors = JSON.parse(readFileSync(new URL('../research/fare-anchors.json', import.meta.url), 'utf8'));

const DATE_BY_SEASON = { regular: '2027-01-23', any: '2027-01-23', offpeak: '2027-01-21', peak: '2027-03-25', peakest: '2026-12-30' };
const KNOWN = new Set(['standard', 'smartex', 'ex-reserve', 'ex-hayatoku-21', 'ex-hayatoku', 'ex-family-hayatoku-7', 'ex-green-hayatoku', 'platt-kodama']);

/** Map an anchor row to a quote request, or null when it is not a product the engine prices. */
function toCase(a) {
  let product = a.product.split(' ')[0];
  let seatClass = a.seatClass;
  if (product === 'supreme-class-cabin') {
    if (!/car 10|range/.test(a.product)) return null; // engine prices the single cabin (car 10)
    product = 'smartex';
    seatClass = 'gran';
  }
  if (!KNOWN.has(product)) return null;
  const date = DATE_BY_SEASON[a.season];
  const type = a.train === 'any' ? 'nozomi' : a.train;
  const train = trainsBetween(date, a.from, a.to).find((t) => t.type === type && (seatClass !== 'gran' || t.supreme));
  if (!train) return null;
  return { fromId: a.from, toId: a.to, train, seatClass, product, passengers: { adults: 1, children: 0 }, date, bookingDate: addDays(date, -25) };
}

const cases = anchors.map((a) => ({ a, c: toCase(a) })).filter((x) => x.c);

describe('fare anchors from research/fare-anchors.json', () => {
  it('covers most anchor rows', () => {
    expect(cases.length).toBeGreaterThanOrEqual(45);
  });
  for (const { a, c } of cases) {
    it(`${a.from}->${a.to} ${a.train} ${a.seatClass} ${a.product} (${a.season}) = ${a.adultYen}`, () => {
      expect(quote(c).perAdult).toBe(a.adultYen);
    });
  }
});
