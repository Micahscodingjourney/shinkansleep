import { describe, it, expect } from 'vitest';
import { plan } from '../engine/planner.js';
import { trainsBetween } from '../engine/timetable.js';
import { placeById } from '../engine/places.js';
import { wakePlan } from '../engine/sleep.js';

const SAT = '2027-01-23';
/** "Tokyo -> Kyoto Saturday, depart after 07:00, 2 adults, fuji seat" */
const REQUEST = {
  fromId: 'tokyo', toId: 'kyoto', date: SAT, passengers: { adults: 2, children: 0 },
  departAfterMin: 7 * 60, seatClass: 'reserved', homePlaceId: 'shibuya',
  prefs: { fuji: true, together: true },
  priorities: { price: 0.5, sleep: 0.5, speed: 0.5, comfort: 0.5, reliability: 0.5 },
  bookingDate: '2026-12-30',
};
const FACT_KEYS = ['dep_time', 'arr_time', 'price_total', 'saving_vs_standard', 'wake_time', 'sleep_gain_min', 'p_late_10',
  'train_name', 'seat_ids', 'product_name', 'arrive_dest_time'];

describe('planner: Tokyo -> Kyoto Saturday after 07:00, 2 adults, Fuji seat', () => {
  const res = plan(REQUEST);
  const labelled = (l) => res.options.find((o) => o.labels.includes(l));

  it('returns 3-6 labelled options, Pareto-optimal first', () => {
    expect(res.options.length).toBeGreaterThanOrEqual(3);
    expect(res.options.length).toBeLessThanOrEqual(6);
    expect(res.outbound).toBe(res.options);
    for (const l of ['cheapest', 'most-sleep', 'fastest', 'balanced', 'fuji', 'safest']) expect(labelled(l), l).toBeTruthy();
    const firstDominated = res.options.findIndex((o) => o.dominated);
    if (firstDominated >= 0) expect(res.options.slice(firstDominated).every((o) => o.dominated)).toBe(true);
    expect(res.options.filter((o) => !o.dominated).length).toBeGreaterThanOrEqual(3);
  });

  it('respects the time window and passengers; facts are complete and consistent', () => {
    for (const o of res.options) {
      expect(o.train.depMin).toBeGreaterThanOrEqual(7 * 60);
      expect(o.train.fromId).toBe('tokyo');
      expect(o.quote.eligible).toBe(true);
      expect(o.seats?.seatIds.length).toBe(2);
      for (const k of FACT_KEYS) expect(o.facts[k], k).not.toBeUndefined();
      expect(o.facts.price_total).toBe(o.quote.total);
      expect(o.facts.saving_vs_standard).toBeGreaterThanOrEqual(0);
      expect(o.facts.fuji_side).toBe('E');
      expect(o.wake.wakeMin).toBe(wakePlan({ train: o.train, home: placeById('shibuya') }).wakeMin);
      for (const v of Object.values(o.scores)) expect(v >= 0 && v <= 1).toBe(true);
    }
  });

  it('cheapest is actually the cheapest, most-sleep has the latest wake, fastest is the shortest ride', () => {
    const prices = res.options.map((o) => o.quote.total);
    expect(labelled('cheapest').quote.total).toBe(Math.min(...prices));
    expect(labelled('most-sleep').wake.wakeMin).toBe(Math.max(...res.options.map((o) => o.wake.wakeMin)));
    expect(labelled('fastest').train.durationMin).toBe(Math.min(...res.options.map((o) => o.train.durationMin)));
    // cheapest is cheaper than any standard ticket for 2 adults on this route (EX discount found)
    expect(labelled('cheapest').quote.total).toBeLessThan(2 * 13850);
    // the latest wake among ALL trains in the search window (07:00-10:00)
    const window = trainsBetween(SAT, 'tokyo', 'kyoto', { afterMin: 420, beforeMin: 600 });
    expect(labelled('most-sleep').train.depMin).toBe(Math.max(...window.map((t) => t.depMin)));
  });

  it('the Fuji option sits on the Fuji (E) side', () => {
    const f = labelled('fuji');
    expect(f.seats.reasons).toContain('fuji');
    expect(f.seats.seatIds.some((id) => id.endsWith('E'))).toBe(true);
  });

  it('is deterministic', () => {
    expect(plan(REQUEST).options.map((o) => o.id)).toEqual(res.options.map((o) => o.id));
  });

  it('price priority 1 / others 0 ranks the cheapest option first', () => {
    const cheapFirst = plan({ ...REQUEST, priorities: { price: 1, sleep: 0, speed: 0, comfort: 0, reliability: 0 } });
    expect(cheapFirst.options[0].quote.total).toBe(Math.min(...cheapFirst.options.map((o) => o.quote.total)));
  });
});

describe('planner: arrive-by including the last mile', () => {
  const req = { ...REQUEST, departAfterMin: undefined, destPlaceId: 'fushimi-inari', arriveByMin: 11 * 60 };
  const res = plan(req);
  it('every option reaches the destination (not just the station) by the deadline', () => {
    expect(res.options.length).toBeGreaterThan(0);
    for (const o of res.options) {
      expect(o.arriveAtDestMin).toBe(o.train.arrMin + 18);
      expect(o.arriveAtDestMin).toBeLessThanOrEqual(11 * 60);
      expect(o.facts.miss_prob_pct).toBeTypeOf('number');
    }
    expect(res.rejected.some((r) => r.reason.startsWith('arrives-too-late'))).toBe(true);
  });
  it('most-sleep is the last train that still makes it', () => {
    const ms = res.options.find((o) => o.labels.includes('most-sleep'));
    const later = trainsBetween(SAT, 'tokyo', 'kyoto', { afterMin: ms.train.depMin + 1, beforeMin: 11 * 60 });
    for (const t of later) expect(t.arrMin + 18).toBeGreaterThan(11 * 60);
  });
  it('a train arriving at the station before 11:00 but too late for the last mile is rejected', () => {
    const tooLate = trainsBetween(SAT, 'tokyo', 'kyoto').filter((t) => t.arrMin <= 660 && t.arrMin + 18 > 660);
    expect(tooLate.length).toBeGreaterThan(0);
    for (const t of tooLate) expect(res.options.some((o) => o.train.id === t.id)).toBe(false);
  });
});

describe('planner: other constraints', () => {
  it('budget filters options and reports over-budget trains', () => {
    const res = plan({ ...REQUEST, budgetYen: 24000 });
    for (const o of res.options) expect(o.quote.total).toBeLessThanOrEqual(24000);
    expect(res.rejected.some((r) => r.reason.startsWith('over-budget'))).toBe(true);
  });
  it('EX member prices only with the EX membership', () => {
    const noEx = plan({ ...REQUEST, bookingDate: '2027-01-20' });
    expect(noEx.options.some((o) => o.quote.product === 'ex-reserve')).toBe(false);
    const ex = plan({ ...REQUEST, bookingDate: '2027-01-20', memberships: ['smartex', 'ex'] });
    expect(ex.options.some((o) => o.quote.product === 'ex-reserve')).toBe(true);
  });
  it('plans a return leg and accepts a POI instead of a station', () => {
    const res = plan({ ...REQUEST, toId: undefined, destPlaceId: 'kiyomizu-dera', return: { date: '2027-01-24', departAfterMin: 16 * 60 } });
    expect(res.request.toId).toBe('kyoto');
    expect(res.inbound?.length).toBeGreaterThan(0);
    for (const o of res.inbound) {
      expect(o.train.fromId).toBe('kyoto');
      expect(o.train.toId).toBe('tokyo');
      expect(o.facts.fuji_side).toBe('A');
    }
  });
  it('returns no options (with reasons) when nothing is on sale yet', () => {
    const res = plan({ ...REQUEST, bookingDate: '2026-11-01' });
    expect(res.options).toEqual([]);
    expect(res.rejected[0].reason).toMatch(/on sale from/);
  });
});
