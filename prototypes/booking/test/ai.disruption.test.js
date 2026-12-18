import { describe, it, expect } from 'vitest';
import { makeStubEngine, BASE_REQUEST } from './ai.stub-engine.js';
import { proposeRebook, rankRebook, alarmProposal, DISRUPTION_PROMPT_VERSION } from '../ai/disruption.js';

const engine = makeStubEngine();
const request = { ...BASE_REQUEST, departAfterMin: 480 };
const plan = engine.plan(request);
const booking = { option: plan.options[0], request }; // 08:00 train
const fake = (script, calls = []) => {
  const s = async (input, opts) => ({ text: JSON.stringify(await s.json(input, opts)) });
  s.json = async (input, opts) => { calls.push({ input, opts }); return script(input, opts); };
  return s;
};

describe('rankRebook (deterministic)', () => {
  it('adds "stay on the delayed train" and ranks it first for a delay when still asleep', () => {
    const nowMin = booking.option.wake.wakeMin - 60; // an hour before the alarm
    const r = rankRebook(booking, { delayMin: 40 }, nowMin, engine);
    expect(r.options[0].kind).toBe('stay');
    expect(r.options[0].train.depMin).toBe(booking.option.train.depMin + 40);
    expect(r.options[0].sleepGainMin).toBe(40);
    expect(r.rule).toBe('Change before departure is free.');
  });
  it('drops options that miss a hard arrive-by deadline to the bottom', () => {
    const req = { ...request, arriveByMin: booking.option.train.arrMin + 20 };
    const r = rankRebook({ ...booking, request: req }, { delayMin: 60 }, booking.option.wake.wakeMin - 60, engine);
    expect(r.options[0].meetsDeadline).toBe(true);
    expect(r.options.at(-1).meetsDeadline).toBe(false);
  });
  it('cancellation: no stay option, earliest feasible alternative wins', () => {
    const r = rankRebook(booking, { delayMin: 0, cancelled: true }, booking.option.wake.wakeMin - 60, engine);
    expect(r.options.every((o) => o.kind !== 'stay')).toBe(true);
    expect(r.options[0].feasible).toBe(true);
  });
  it('is deterministic', () => {
    const a = JSON.stringify(rankRebook(booking, { delayMin: 25 }, 300, engine));
    const b = JSON.stringify(rankRebook(booking, { delayMin: 25 }, 300, engine));
    expect(a).toBe(b);
  });
});

describe('alarm proposal', () => {
  it('is a proposal only and not applicable once the alarm has rung', () => {
    const rec = { wake: { wakeMin: booking.option.wake.wakeMin + 40 } };
    const before = alarmProposal(booking, rec, booking.option.wake.wakeMin - 30);
    expect(before).toMatchObject({ deltaMin: 40, applicable: true, requiresConfirmation: true });
    const after = alarmProposal(booking, rec, booking.option.wake.wakeMin + 1);
    expect(after.applicable).toBe(false);
  });
});

describe('proposeRebook', () => {
  const nowMin = booking.option.wake.wakeMin - 60;
  it('rules: summary with real numbers, alarm shift and rule', async () => {
    const r = await proposeRebook(booking, { delayMin: 40 }, nowMin, null, { engine });
    expect(r.source).toBe('rules');
    expect(r.summary).toMatch(/is running 40 min late\. Stay on it: you can sleep until \d\d:\d\d \(40 min more\)/);
    expect(r.alarm).toMatchObject({ deltaMin: 40, applicable: true, requiresConfirmation: true });
    expect(r.recommendedIndex).toBe(0);
  });
  it('llm: slot template accepted', async () => {
    const calls = [];
    const s = fake(async () => ({ summary: '{booked_train_name} is {delay_min} late. Stay in bed: alarm {rec_wake_time}, arrive {rec_arrive_dest_time}.' }), calls);
    const r = await proposeRebook(booking, { delayMin: 40 }, nowMin, s, { engine });
    expect(r.source).toBe('llm');
    expect(r.summary).toMatch(/^(Nozomi|Hikari) \d+ is 40 min late\. Stay in bed: alarm \d\d:\d\d, arrive \d\d:\d\d\.$/);
    expect(calls[0].input).toContain(DISRUPTION_PROMPT_VERSION);
    expect(calls[0].opts.modelTier).toBe('quick');
  });
  it('llm says "cancelled" for a delay, or writes raw numbers -> rejected -> template', async () => {
    for (const summary of ['{booked_train_name} is cancelled.', 'Your train is 45 minutes late.', 'Stay: you will definitely arrive at {rec_arr_time}.']) {
      const r = await proposeRebook(booking, { delayMin: 40 }, nowMin, fake(async () => ({ summary })), { engine });
      expect(r.source).toBe('rules');
      expect(r.diagnostics.length).toBeGreaterThan(0);
    }
  });
  it('cancellation wording is allowed when the train is cancelled', async () => {
    const s = fake(async () => ({ summary: '{booked_train_name} is cancelled. Take {rec_train_name} at {rec_dep_time}.' }));
    const r = await proposeRebook(booking, { delayMin: 0, cancelled: true }, nowMin, s, { engine });
    expect(r.source).toBe('llm');
    expect(r.summary).toMatch(/is cancelled\. Take/);
  });
  it('sampler failure -> template', async () => {
    const r = await proposeRebook(booking, { delayMin: 40 }, nowMin, fake(async () => { throw { code: 'rate_limited' }; }), { engine });
    expect(r.source).toBe('rules');
    expect(r.diagnostics).toEqual(['llm-error:rate_limited']);
  });
});
