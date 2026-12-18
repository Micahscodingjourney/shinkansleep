import { describe, it, expect } from 'vitest';
import { plan } from '../engine/planner.js';
import { rebookOptions } from '../engine/rebook.js';

const REQUEST = {
  fromId: 'tokyo', toId: 'kyoto', date: '2027-01-23', passengers: { adults: 2, children: 0 },
  departAfterMin: 7 * 60, homePlaceId: 'shibuya', prefs: { fuji: true }, bookingDate: '2027-01-20',
};
const res = plan(REQUEST);
const smartex = res.options.find((o) => o.quote.product === 'smartex');
const booking = { option: smartex, request: REQUEST };
const NOW = 5 * 60;

describe('rebook', () => {
  it('fixture: booked a smartEX Nozomi', () => {
    expect(smartex).toBeTruthy();
    expect(smartex.train.type).toBe('nozomi');
  });

  it('45 min delay: keep the train and sleep 45 min longer; no refund; free changes offered', () => {
    const r = rebookOptions(booking, { delayMin: 45 }, NOW);
    expect(r.expressRefundYen).toBe(0);
    expect(r.rule).toMatch(/free change/);
    const keep = r.options.find((o) => o.kind === 'keep');
    expect(keep.deltaSleepMin).toBe(45);
    expect(keep.deltaYen).toBe(0);
    expect(keep.wake.wakeMin).toBe(smartex.wake.wakeMin + 45);
    expect(r.options.length).toBeGreaterThan(1);
    for (const o of r.options.filter((x) => x.kind === 'change')) {
      // line-wide hold: nothing can leave before the delayed train's original slot + remaining delay
      expect(o.effectiveDepMin).toBeGreaterThanOrEqual(smartex.train.depMin);
      expect(o.wake.leaveMin).toBeGreaterThanOrEqual(NOW);
    }
  });

  it('45 min delay on a single train (not line-wide): an earlier-arriving train is the top pick', () => {
    const r = rebookOptions(booking, { delayMin: 45, lineWide: false }, NOW);
    expect(r.options[0].kind).toBe('change');
    expect(r.options[0].effectiveArrMin).toBeLessThan(smartex.train.arrMin + 45);
    expect(r.options.some((o) => o.kind === 'keep')).toBe(true);
  });

  it('2h+ delay refunds the limited express fee', () => {
    const r = rebookOptions(booking, { delayMin: 130 }, NOW);
    expect(r.expressRefundYen).toBe(2 * (13970 - 8360));
    const keep = r.options.find((o) => o.kind === 'keep');
    expect(keep.deltaYen).toBe(-r.expressRefundYen);
    expect(r.rule).toMatch(/2h/);
  });

  it('cancellation: full refund or free move to another train, sorted by least disruption', () => {
    const r = rebookOptions(booking, { delayMin: 0, cancelled: true }, NOW);
    expect(r.rule).toMatch(/cancelled/i);
    expect(r.options.length).toBeGreaterThanOrEqual(3);
    expect(r.options.every((o) => o.kind === 'change' && o.deltaYen === 0)).toBe(true);
    expect(r.options.some((o) => o.train.id === smartex.train.id)).toBe(false);
    expect(Math.abs(r.options[0].effectiveArrMin - smartex.train.arrMin)).toBeLessThanOrEqual(30);
  });

  it('a no-change product (EX Hayatoku 21) only offers keeping the train for a short delay', () => {
    const early = plan({ ...REQUEST, bookingDate: '2026-12-30' });
    const h21 = early.options.find((o) => o.quote.product === 'ex-hayatoku-21');
    expect(h21).toBeTruthy();
    const r = rebookOptions({ option: h21, request: REQUEST }, { delayMin: 45 }, NOW);
    expect(r.rule).toMatch(/cannot be changed/);
    expect(r.options.map((o) => o.kind)).toEqual(['keep']);
  });

  it('respects the arrive-by deadline first', () => {
    const req = { ...REQUEST, destPlaceId: 'fushimi-inari', arriveByMin: 12 * 60 + 30, departAfterMin: undefined };
    const p = plan(req);
    const opt = p.options.find((o) => o.quote.product === 'smartex') ?? p.options[0];
    const r = rebookOptions({ option: opt, request: req }, { delayMin: 0, cancelled: true }, NOW);
    if (r.options.some((o) => o.meetsArriveBy)) expect(r.options[0].meetsArriveBy).toBe(true);
  });
});
