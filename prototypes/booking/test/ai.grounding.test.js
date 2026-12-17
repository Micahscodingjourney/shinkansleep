import { describe, it, expect } from 'vitest';
import {
  extractMentions, checkGrounded, fillSlots, checkTemplate, renderGrounded, formatFact, kanjiToNumber, stationsIn, GroundingError,
} from '../ai/grounding.js';

const facts = {
  train_name: 'Nozomi 21',
  dep_time: '07:12',
  arr_time: '09:27',
  price_total: 14170,
  saving_vs_standard: 1100,
  wake_time: '06:05',
  sleep_gain_min: 25,
  p_late_10: 0.08,
  seat_ids: '7-12E',
  product_name: 'smartEX',
  duration_min: 135,
  from_name: 'Tokyo',
  to_name: 'Kyoto',
};

describe('extractMentions', () => {
  it('reads clock times in many forms', () => {
    const v = (s) => extractMentions(s).filter((m) => m.kind === 'time').map((m) => m.value);
    expect(v('leaves 7:12')).toEqual([432]);
    expect(v('leaves 07:12')).toEqual([432]);
    expect(v('wake at 6:05 am')).toEqual([365]);
    expect(v('arrive 9:27pm')).toEqual([21 * 60 + 27]);
    expect(v('7時12分に出発')).toEqual([432]);
    expect(v('7時半')).toEqual([450]);
    expect(v('午後3時')).toEqual([900]);
    expect(v('七時十二分')).toEqual([432]);
    expect(v('７：１２')).toEqual([432]);
  });
  it('reads yen in many forms', () => {
    const v = (s) => extractMentions(s).filter((m) => m.kind === 'yen').map((m) => m.value);
    expect(v('¥14,170')).toEqual([14170]);
    expect(v('14170 yen')).toEqual([14170]);
    expect(v('14,170円')).toEqual([14170]);
    expect(v('1万4170円')).toEqual([14170]);
    expect(v('1.5万円')).toEqual([15000]);
    expect(v('￥１４，１７０')).toEqual([14170]);
  });
  it('reads percents, durations, words and kanji', () => {
    const k = (s) => extractMentions(s).map((m) => `${m.kind}:${m.value}`);
    expect(k('8% chance')).toEqual(['percent:8']);
    expect(k('8パーセント')).toEqual(['percent:8']);
    expect(k('25 min more')).toEqual(['duration:25']);
    expect(k('2 h 15 min')).toEqual(['duration:135']);
    expect(k('2時間15分')).toEqual(['duration:135']);
    expect(k('half an hour')).toEqual(['duration:30']);
    expect(k('twenty-five minutes')).toEqual(['number:25']);
    expect(k('three adults')).toEqual(['number:3']);
    expect(kanjiToNumber('二十五')).toBe(25);
    expect(kanjiToNumber('千五百')).toBe(1500);
  });
  it('does not treat pronoun "one", N700S or 十分 (enough) as numbers', () => {
    expect(extractMentions('the cheapest one on the N700S')).toEqual([]);
    expect(extractMentions('時間は十分あります')).toEqual([]);
    expect(extractMentions('一番安い')).toEqual([]);
  });
});

describe('checkGrounded', () => {
  it('accepts text whose every number is a fact', () => {
    const r = checkGrounded('Nozomi 21 leaves 07:12 and costs ¥14,170, so you can sleep until 6:05 (25 min more). 8% risk.', facts);
    expect(r).toEqual({ ok: true, violations: [] });
  });
  it('accepts the same facts in Japanese forms', () => {
    const r = checkGrounded('のぞみ21号は7時12分発、14,170円。6時5分まで眠れます（25分長く）。', facts);
    expect(r.ok).toBe(true);
  });
  it('accepts 12h forms of 24h facts', () => {
    expect(checkGrounded('arrives 9:27 am', facts).ok).toBe(true);
    expect(checkGrounded('arrives at 9:27', { arr_time: '21:27' }).ok).toBe(true);
  });
  it('accepts hours and minutes of a duration fact', () => {
    expect(checkGrounded('a ride of 2 h 15 min', facts).ok).toBe(true);
  });
  it('rejects a hallucinated time, price, percent and number word', () => {
    expect(checkGrounded('leaves 07:15', facts).violations).toContain('number:07:15');
    expect(checkGrounded('only ¥12,000', facts).ok).toBe(false);
    expect(checkGrounded('12,000円で', facts).ok).toBe(false);
    expect(checkGrounded('a 30% chance', facts).ok).toBe(false);
    expect(checkGrounded('you gain forty minutes', facts).ok).toBe(false);
    expect(checkGrounded('六時半に起床', facts).ok).toBe(false);
  });
  it('rejects stations not in the facts or request', () => {
    expect(checkGrounded('change at Nagoya', facts).violations).toContain('station:nagoya');
    expect(checkGrounded('名古屋で乗り換え', facts).ok).toBe(false);
    expect(checkGrounded('Tokyo to Kyoto', facts).ok).toBe(true);
    expect(checkGrounded('change at Nagoya', facts, { allowedStations: ['nagoya'] }).ok).toBe(true);
  });
  it('does not read 京都 inside 東京都', () => {
    expect([...stationsIn('東京都内から')]).toEqual(['tokyo']);
    expect([...stationsIn('Shin-Osaka')]).toEqual(['shin-osaka']);
    expect([...stationsIn('Higashi-Hiroshima')]).toEqual(['higashi-hiroshima']);
  });
  it('rejects guarantees always and cancellation words unless cancelled', () => {
    expect(checkGrounded('You will definitely make it', facts).ok).toBe(false);
    expect(checkGrounded('必ず間に合います', facts).ok).toBe(false);
    expect(checkGrounded('The train is cancelled', facts).ok).toBe(false);
    expect(checkGrounded('The train is cancelled', { ...facts, status: 'cancelled' }).ok).toBe(true);
  });
});

describe('templates', () => {
  it('fills slots with formatted facts', () => {
    expect(fillSlots('Leaves {dep_time}, so you can sleep until {wake_time}', facts)).toBe('Leaves 07:12, so you can sleep until 06:05');
    expect(fillSlots('{price_total}, {sleep_gain_min} more, {p_late_10} risk', facts)).toBe('¥14,170, 25 min more, 8% risk');
    expect(fillSlots('{price_total}、{sleep_gain_min}', facts, { lang: 'ja' })).toBe('14,170円、25分');
    expect(formatFact('duration_min', 135)).toBe('2 h 15 min');
    expect(formatFact('duration_min', 135, 'ja')).toBe('2時間15分');
  });
  it('throws on an unknown slot', () => {
    expect(() => fillSlots('at {made_up}', facts)).toThrow(GroundingError);
  });
  it('rejects raw numbers in model templates (before filling)', () => {
    expect(checkTemplate('Leaves {dep_time}, 25 min more sleep', facts).violations).toContain('raw-number:25 min');
    expect(checkTemplate('Leaves at seven', facts).ok).toBe(false);
    expect(checkTemplate('七時に出発', facts).ok).toBe(false);
    expect(checkTemplate('Leaves {dep_time}', facts).ok).toBe(true);
    expect(checkTemplate('Leaves {dep_tme}', facts).violations).toContain('unknown-slot:dep_tme');
  });
  it('renderGrounded runs the whole pipeline', () => {
    expect(renderGrounded('Sleep until {wake_time} on {train_name}.', facts)).toEqual({ ok: true, text: 'Sleep until 06:05 on Nozomi 21.' });
    expect(renderGrounded('Sleep until {wake_time}, guaranteed.', facts).ok).toBe(false);
    expect(renderGrounded('Change at Nagoya at {dep_time}.', facts).ok).toBe(false);
  });
});
