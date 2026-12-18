import { describe, it, expect } from 'vitest';
import { baseFare, fareKm, expressFee, quote, bestQuotes, PRODUCTS, season } from '../engine/fares.js';
import { trainsBetween } from '../engine/timetable.js';
import { addDays } from '../engine/time.js';

const SAT = '2027-01-23'; // regular season Saturday
const THU = '2027-01-21'; // off-peak Thursday
const nozomi = (date, from = 'tokyo', to = 'kyoto') => trainsBetween(date, from, to).find((t) => t.type === 'nozomi' && t.depMin >= 9 * 60);
const ofType = (date, type, from = 'tokyo', to = 'kyoto') => trainsBetween(date, from, to).find((t) => t.type === type && t.depMin >= 9 * 60);

// Published totals, Tokyo -> station, regular season: [Nozomi reserved, Hikari/Kodama reserved, non-reserved]
// https://shinkansen.tabiris.com/fare02.html (cross-checked with ekitan / jr-shinkansen.net for Kyoto and Shin-Osaka)
const PUBLISHED = {
  'shin-yokohama': [3010, 2800, 1380], odawara: [null, 3810, 3280], atami: [null, 4270, 3740], mishima: [null, 4600, 4070],
  'shin-fuji': [null, 5700, 5170], shizuoka: [null, 6470, 5940], kakegawa: [null, 8000, 7470], hamamatsu: [null, 8440, 7910],
  toyohashi: [null, 9100, 8570], 'mikawa-anjo': [null, 10430, 9900], nagoya: [11300, 11090, 10560], 'gifu-hashima': [null, 11310, 10780],
  maibara: [null, 12630, 12100], kyoto: [14170, 13850, 13320], 'shin-osaka': [14720, 14400, 13870], 'shin-kobe': [15490, 14950, 14420],
  himeji: [16570, 15930, 15400], okayama: [17770, 17130, 16600], fukuyama: [18310, 17460, 16930], hiroshima: [19760, 18910, 18380],
  tokuyama: [21170, 20110, 19580], 'shin-yamaguchi': [22060, 21000, 20470], kokura: [23150, 22090, 21560], hakata: [23810, 22750, 22220],
};

describe('base fare and express fee', () => {
  it('reproduces the published Tokyo-Kyoto components', () => {
    expect(fareKm('tokyo', 'kyoto')).toBe(513.6);
    expect(baseFare(513.6)).toBe(8360);
    expect(expressFee('tokyo', 'kyoto', 'nozomi', 'reserved', 'regular')).toBe(5810);
    expect(expressFee('tokyo', 'kyoto', 'hikari', 'reserved', 'regular')).toBe(5490);
    expect(expressFee('tokyo', 'kyoto', 'nozomi', 'nonreserved', 'regular')).toBe(4960);
    expect(expressFee('tokyo', 'kyoto', 'nozomi', 'green', 'regular')).toBe(10680);
  });
  it('reproduces all 24 published Tokyo -> station totals', () => {
    for (const [id, [n, h, nr]] of Object.entries(PUBLISHED)) {
      const fare = baseFare(fareKm('tokyo', id));
      if (n) expect(fare + expressFee('tokyo', id, 'nozomi', 'reserved'), `${id} nozomi`).toBe(n);
      expect(fare + expressFee('tokyo', id, 'hikari', 'reserved'), `${id} hikari`).toBe(h);
      expect(fare + expressFee('tokyo', id, 'kodama', 'nonreserved'), `${id} non-reserved`).toBe(nr);
    }
  });
  it('Shinagawa prices like Tokyo for long trips; seasons only move reserved seats', () => {
    expect(baseFare(fareKm('shinagawa', 'kyoto'))).toBe(8360);
    expect(expressFee('shinagawa', 'kyoto', 'nozomi', 'reserved')).toBe(5810);
    expect(expressFee('tokyo', 'kyoto', 'nozomi', 'reserved', 'peakest')).toBe(6210);
    expect(expressFee('tokyo', 'kyoto', 'nozomi', 'reserved', 'offpeak')).toBe(5610);
    expect(expressFee('tokyo', 'kyoto', 'nozomi', 'nonreserved', 'peakest')).toBe(4960);
    expect(expressFee('tokyo', 'kyoto', 'nozomi', 'green', 'peak')).toBe(10680);
  });
});

describe('quote', () => {
  it('ANCHOR: Tokyo -> Kyoto, Nozomi, reserved, standard ticket, regular season, adult = 14,170 yen', () => {
    expect(season(SAT)).toBe('regular');
    const q = quote({ fromId: 'tokyo', toId: 'kyoto', train: nozomi(SAT), seatClass: 'reserved', product: 'standard', passengers: { adults: 1, children: 0 }, date: SAT, bookingDate: addDays(SAT, -10) });
    expect(q.eligible).toBe(true);
    expect(q.perAdult).toBe(14170);
    expect(q.total).toBe(14170);
    expect(q.breakdown.reduce((a, b) => a + b.yen, 0)).toBe(14170);
  });

  it('child fares are half of each component, rounded down to 10 yen', () => {
    const q = quote({ fromId: 'tokyo', toId: 'kyoto', train: nozomi(SAT), product: 'standard', passengers: { adults: 2, children: 1 }, date: SAT, bookingDate: addDays(SAT, -10) });
    // 8,360 / 2 = 4,180 ; 5,810 / 2 = 2,905 -> 2,900
    expect(q.perChild).toBe(7080);
    expect(q.total).toBe(2 * 14170 + 7080);
    // Peak season: express 6,010 / 2 = 3,005 -> 3,000 (rounding is per component, not on the 14,370 total)
    const peak = '2027-03-26';
    const qp = quote({ fromId: 'tokyo', toId: 'kyoto', train: nozomi(peak), product: 'standard', passengers: { adults: 0, children: 1 }, date: peak, bookingDate: addDays(peak, -10) });
    expect(qp.perChild).toBe(4180 + 3000);
    expect(qp.perChild % 10).toBe(0);
  });

  it('uses the published smartEX / EX prices for Tokyo-Kyoto', () => {
    const args = { fromId: 'tokyo', toId: 'kyoto', train: nozomi(SAT), seatClass: 'reserved', passengers: { adults: 1, children: 0 }, date: SAT, bookingDate: addDays(SAT, -10) };
    expect(quote({ ...args, product: 'smartex' }).perAdult).toBe(13970);
    expect(quote({ ...args, product: 'ex-reserve' }).perAdult).toBe(13680);
    expect(quote({ ...args, product: 'ex-hayatoku-21' }).perAdult).toBe(12430);
    const h = ofType(SAT, 'hikari');
    expect(quote({ ...args, train: h, product: 'ex-hayatoku' }).perAdult).toBe(11940);
    expect(quote({ ...args, train: h, product: 'smartex' }).perAdult).toBe(13650);
  });

  it('EX Hayatoku 21 needs 21 days', () => {
    // find a Nozomi whose discount quota is not sold out (seeded), then move the booking date
    const trains = trainsBetween(SAT, 'tokyo', 'kyoto').filter((t) => t.type === 'nozomi');
    const base = { fromId: 'tokyo', toId: 'kyoto', seatClass: 'reserved', product: 'ex-hayatoku-21', passengers: { adults: 1, children: 0 }, date: SAT };
    const t = trains.find((x) => quote({ ...base, train: x, bookingDate: addDays(SAT, -21) }).eligible);
    expect(t).toBeTruthy();
    const ok = quote({ ...base, train: t, bookingDate: addDays(SAT, -21) });
    expect(ok.eligible).toBe(true);
    expect(ok.bookBy).toContain(addDays(SAT, -21));
    const late = quote({ ...base, train: t, bookingDate: addDays(SAT, -20) });
    expect(late.eligible).toBe(false);
    expect(late.reason).toMatch(/21\+ days/);
    const hikari = quote({ ...base, train: ofType(SAT, 'hikari'), bookingDate: addDays(SAT, -25) });
    expect(hikari.eligible).toBe(false);
    expect(hikari.reason).toMatch(/Nozomi/);
  });

  it('other eligibility rules: Platt Kodama only Kodama, Family needs 2+ on weekends, Green Hayatoku needs Green, sales window', () => {
    const base = { fromId: 'tokyo', toId: 'kyoto', passengers: { adults: 2, children: 0 }, date: SAT, bookingDate: addDays(SAT, -10) };
    expect(quote({ ...base, train: nozomi(SAT), product: 'platt-kodama' }).reason).toMatch(/Kodama only/);
    const k = quote({ ...base, train: ofType(SAT, 'kodama'), product: 'platt-kodama' });
    expect(k.perAdult).toBe(11470); // C tier (weekend), published
    expect(k.notes.join(' ')).toMatch(/drink/);
    expect(quote({ ...base, passengers: { adults: 1, children: 0 }, train: ofType(SAT, 'hikari'), product: 'ex-family-hayatoku-7' }).reason).toMatch(/2-6/);
    expect(quote({ ...base, date: THU, bookingDate: addDays(THU, -10), train: ofType(THU, 'hikari'), product: 'ex-family-hayatoku-7' }).reason).toMatch(/weekends/);
    expect(quote({ ...base, train: nozomi(SAT), seatClass: 'reserved', product: 'ex-green-hayatoku' }).reason).toMatch(/Green/);
    expect(quote({ ...base, train: nozomi(SAT), seatClass: 'gran', product: 'standard' }).eligible).toBe(false);
    const tooEarly = quote({ ...base, bookingDate: addDays(SAT, -45), train: nozomi(SAT), product: 'standard' });
    expect(tooEarly.eligible).toBe(false);
    expect(tooEarly.reason).toMatch(/on sale from 2026-12-23/);
    const exRequest = quote({ ...base, bookingDate: addDays(SAT, -34), train: nozomi(SAT), product: 'smartex' });
    expect(exRequest.eligible).toBe(true);
    expect(exRequest.notes.join(' ')).toMatch(/Advance request/);
  });

  it('peakest season: Nozomi all-reserved, no discount products', () => {
    const d = '2026-12-30';
    const t = nozomi(d);
    const base = { fromId: 'tokyo', toId: 'kyoto', train: t, passengers: { adults: 1, children: 0 }, date: d, bookingDate: '2026-12-05' };
    expect(quote({ ...base, seatClass: 'nonreserved', product: 'standard' }).eligible).toBe(false);
    expect(quote({ ...base, seatClass: 'reserved', product: 'standard' }).perAdult).toBe(14570);
    expect(quote({ ...base, seatClass: 'reserved', product: 'ex-hayatoku-21' }).eligible).toBe(false);
  });

  it('bestQuotes lists every product, eligible first then cheapest', () => {
    const qs = bestQuotes({ fromId: 'tokyo', toId: 'kyoto', train: ofType(SAT, 'kodama'), seatClass: 'reserved', passengers: { adults: 2, children: 0 }, date: SAT, bookingDate: addDays(SAT, -10) });
    expect(qs.length).toBe(Object.keys(PRODUCTS).length);
    const firstIneligible = qs.findIndex((q) => !q.eligible);
    expect(qs.slice(firstIneligible).every((q) => !q.eligible)).toBe(true);
    const eligible = qs.filter((q) => q.eligible);
    for (let i = 1; i < eligible.length; i++) expect(eligible[i].total).toBeGreaterThanOrEqual(eligible[i - 1].total);
    expect(eligible[0].total).toBeLessThan(qs.find((q) => q.product === 'standard').total);
    for (const q of qs) {
      expect(q.changeRule.length).toBeGreaterThan(10);
      expect(q.refundRule.length).toBeGreaterThan(5);
    }
  });

  it('marks derived prices as model for pairs without published EX prices', () => {
    const t = nozomi(SAT, 'nagoya', 'hiroshima');
    const q = quote({ fromId: 'nagoya', toId: 'hiroshima', train: t, product: 'ex-hayatoku-21', passengers: { adults: 1, children: 0 }, date: SAT, bookingDate: addDays(SAT, -25) });
    expect(q.model).toBe(true);
    expect(q.notes.join(' ')).toMatch(/MODEL/);
    const std = quote({ fromId: 'nagoya', toId: 'hiroshima', train: t, product: 'standard', passengers: { adults: 1, children: 0 }, date: SAT, bookingDate: addDays(SAT, -25) });
    expect(q.perAdult).toBeLessThan(std.perAdult);
  });

  it('Supreme Class (seatClass gran) is online-only and only on Supreme-equipped Nozomi', () => {
    const all = trainsBetween(SAT, 'tokyo', 'kyoto');
    const supreme = all.find((t) => t.supreme);
    const plain = all.find((t) => t.type === 'nozomi' && !t.supreme);
    const perDir = all.filter((t) => t.supreme).length;
    expect(perDir).toBeGreaterThanOrEqual(10);
    expect(perDir).toBeLessThanOrEqual(14);
    const base = { fromId: 'tokyo', toId: 'kyoto', seatClass: 'gran', passengers: { adults: 1, children: 0 }, date: SAT, bookingDate: addDays(SAT, -10) };
    const ok = quote({ ...base, train: supreme, product: 'smartex' });
    expect(ok.eligible).toBe(true);
    expect(ok.perAdult).toBe(41230);
    expect(quote({ ...base, train: plain, product: 'smartex' }).reason).toMatch(/Supreme/);
    expect(quote({ ...base, train: supreme, product: 'standard' }).reason).toMatch(/online only/);
  });

  it('EX Hayatoku 7 is Nozomi on Tokaido-Sanyo through trips (published Tokyo-Hiroshima 16,380)', () => {
    const t = nozomi(SAT, 'tokyo', 'hiroshima');
    const q = quote({ fromId: 'tokyo', toId: 'hiroshima', train: t, product: 'ex-hayatoku', passengers: { adults: 1, children: 0 }, date: SAT, bookingDate: addDays(SAT, -10) });
    expect(q.perAdult).toBe(16380);
    expect(q.reason ?? '').not.toMatch(/Hikari/);
  });
});

