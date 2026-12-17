import { describe, it, expect } from 'vitest';
import { delayRisk, missProbability } from '../engine/risk.js';
import { wakePlan, sleepGain } from '../engine/sleep.js';
import { placeById } from '../engine/places.js';
import { trainsBetween } from '../engine/timetable.js';

const D = '2027-01-21';
const t = trainsBetween(D, 'tokyo', 'kyoto').find((x) => x.type === 'nozomi' && x.depMin >= 9 * 60);

describe('delay risk', () => {
  it('is low on a clear day on the Tokaido', () => {
    const r = delayRisk(t, D);
    expect(r.p10).toBeLessThan(0.05);
    expect(r.p30).toBeLessThan(r.p10);
    expect(r.expectedMin).toBeLessThan(2);
    expect(r.factors[0].code).toBe('base:tokaido');
  });
  it('heavy rain hits the Shizuoka section, snow hits Sekigahara, typhoon hits everything', () => {
    const clear = delayRisk(t, D).p10;
    const rain = delayRisk(t, D, { weather: 'heavy-rain' });
    expect(rain.p10).toBeGreaterThan(clear * 4);
    expect(rain.factors.map((f) => f.code)).toContain('heavy-rain:shizuoka-section');
    const snow = delayRisk(t, D, { weather: 'snow' });
    expect(snow.factors.map((f) => f.code)).toContain('snow:sekigahara');
    const shortHop = trainsBetween(D, 'tokyo', 'shin-yokohama')[0];
    expect(delayRisk(shortHop, D, { weather: 'snow' }).factors.map((f) => f.code)).not.toContain('snow:sekigahara');
    expect(delayRisk(t, D, { weather: 'typhoon' }).p30).toBeGreaterThan(0.1);
    expect(delayRisk(t, D, { weather: 'heavy-rain' })).toEqual(rain); // deterministic
  });
  it('miss probability falls with slack and is 1 when already late', () => {
    const r = delayRisk(t, D);
    expect(missProbability(600, 590, r)).toBe(1);
    const p0 = missProbability(600, 600, r);
    const p10 = missProbability(600, 610, r);
    const p60 = missProbability(600, 660, r);
    expect(p0).toBeGreaterThan(p10);
    expect(p10).toBeCloseTo(r.p10, 3);
    expect(p60).toBeLessThan(r.p30);
  });
});

describe('wake plan', () => {
  it('wake = departure - buffer - first mile - prep', () => {
    const home = placeById('shibuya');
    const w = wakePlan({ train: t, home });
    expect(w.firstMileMin).toBe(25);
    expect(w.platformByMin).toBe(t.depMin - 10);
    expect(w.leaveMin).toBe(t.depMin - 10 - 25);
    expect(w.wakeMin).toBe(t.depMin - 10 - 25 - 35);
    expect(wakePlan({ train: t, home: null, prepMin: 20, bufferMin: 5 }).wakeMin).toBe(t.depMin - 25);
  });
  it('uses alternative stations and sleepGain compares plans', () => {
    const shinagawaTrain = { ...t, fromId: 'shinagawa', depMin: t.depMin + 7 };
    const w = wakePlan({ train: shinagawaTrain, home: placeById('shibuya') });
    expect(w.firstMileMin).toBe(20);
    const a = wakePlan({ train: t, home: placeById('shibuya') });
    expect(sleepGain(a, w)).toBe(7 + 5);
  });
});
