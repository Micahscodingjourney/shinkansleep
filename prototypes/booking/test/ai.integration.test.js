// The AI layer over the REAL engine (engine/index.js): golden intents -> plan, explanations,
// concierge answers and disruption proposals, all grounded. No model: recorded fakes only.
import { describe, it, expect } from 'vitest';
import * as engine from '../engine/index.js';
import golden from '../ai/evals/intents.golden.json' with { type: 'json' };
import { parseIntentFallback, resolveIntent, understand } from '../ai/intent.js';
import { explainPlans, askConcierge, suggestQuestions, applyRequestPatch } from '../ai/concierge.js';
import { proposeRebook } from '../ai/disruption.js';
import { checkGrounded } from '../ai/grounding.js';

const ctx = { today: '2026-12-17', nowMin: 600 };

describe('golden intents plan on the real engine', () => {
  it('every resolved request with a destination is accepted by engine.plan', () => {
    let planned = 0;
    let withOptions = 0;
    for (const c of golden.cases) {
      const { request } = resolveIntent(parseIntentFallback(c.text, c.ctx), c.ctx);
      if (!request.toId || request.toId === request.fromId) continue;
      const r = engine.plan(request);
      planned++;
      if (r.options.length) withOptions++;
    }
    expect(planned).toBeGreaterThanOrEqual(50);
    expect(withOptions / planned).toBeGreaterThanOrEqual(0.85);
  }, 30_000); // ~70 full plans in one test: ~3.5 s locally, slower on shared CI runners
});

describe('end to end: "meeting near Kyoto Station at 10, cheapest, hate early mornings"', async () => {
  const u = await understand('I have a meeting near Kyoto Station at 10 on Saturday, cheapest way, I hate early mornings', ctx, null);
  const pr = engine.plan(u.request);

  it('parses to arriveBy 09:45 with price+sleep priorities and gets options that arrive in time', () => {
    expect(u.request).toMatchObject({ fromId: 'tokyo', toId: 'kyoto', date: '2026-12-19', arriveByMin: 585 });
    expect(pr.options.length).toBeGreaterThan(0);
    for (const o of pr.options) expect(o.arriveAtDestMin).toBeLessThanOrEqual(585);
  });

  it('explanations are grounded in each option\'s facts', async () => {
    const ex = await explainPlans(pr, null);
    for (const o of pr.options) {
      const text = ex.perOption[o.id];
      expect(text).not.toMatch(/undefined|NaN|\{/);
      expect(checkGrounded(text, ex.facts[o.id], { allowedStations: ['mishima', 'shin-fuji'] })).toEqual({ ok: true, violations: [] });
    }
    expect(ex.headline).toMatch(/Tokyo to Kyoto/);
  });

  it('every suggested question gets a real answer; patches re-plan cleanly', async () => {
    for (const lang of ['en', 'ja']) {
      for (const c of suggestQuestions(pr, { max: 10, lang })) {
        const a = await askConcierge(c.question, pr, null, { lang });
        expect(a.answer).not.toMatch(/undefined|NaN|\{|null/);
        expect(a.answer.length).toBeGreaterThan(10);
        if (a.proposedRequestPatch) {
          const r2 = engine.plan(applyRequestPatch(pr.request, a.proposedRequestPatch));
          expect(Array.isArray(r2.options)).toBe(true);
        }
      }
    }
  });

  it('LLM concierge over real tools: what-if later gives a grounded answer and the evaluated patch', async () => {
    const s = { json: async (prompt, opts) => {
      const r = await opts.tools.find((t) => t.name === 'plan_trip').execute({ patch: { depart_after_shift_min: 30 } });
      return { answer: `{${r.ref}_1_train_name} at {${r.ref}_1_dep_time}: alarm {${r.ref}_1_wake_time}, {${r.ref}_1_price_total}.`, patch_ref: r.ref };
    } };
    // a trip with room to move (no hard arrive-by)
    const free = engine.plan(resolveIntent(parseIntentFallback('Kyoto Saturday morning', ctx), ctx).request);
    const a = await askConcierge('what if I leave 30 minutes later?', free, s);
    expect(a.source).toBe('llm');
    expect(a.answer).toMatch(/^(Nozomi|Hikari|Kodama) \d+ at \d\d:\d\d: alarm \d\d:\d\d, ¥[\d,]+\.$/);
    expect(a.proposedRequestPatch.departAfterMin).toBe(free.options[0].train.depMin + 30);
    // and with the 09:45 deadline nothing fits 30 min later: the model's slots do not exist -> honest rules answer
    const b = await askConcierge('what if I leave 30 minutes later?', pr, s);
    expect(b.source).toBe('rules');
    expect(b.diagnostics.join()).toMatch(/unknown-slot/);
  });
});

describe('disruption on the real engine', () => {
  const req = resolveIntent(parseIntentFallback('Kyoto tomorrow after 8', ctx), ctx).request;
  const pr = engine.plan(req);
  const booking = { option: pr.options[0], request: req };
  const asleep = booking.option.wake.wakeMin - 90;

  it('40 min delay while asleep: keep the train, alarm +40 proposed', async () => {
    const r = await proposeRebook(booking, { delayMin: 40 }, asleep, null);
    expect(r.options[r.recommendedIndex].kind).toBe('stay');
    expect(r.alarm).toMatchObject({ deltaMin: 40, applicable: true, requiresConfirmation: true });
    expect(r.summary).toMatch(/40 min late/);
    expect(r.ruleText).toMatch(/free change|cannot be changed/);
  });
  it('2h+ delay: the express fee refund is a fact, shown when staying is recommended', async () => {
    const r = await proposeRebook(booking, { delayMin: 130 }, asleep, null);
    expect(r.facts.express_refund_yen).toBeGreaterThan(0);
    const stay = r.options.find((o) => o.kind === 'stay');
    expect(stay.facts.refund_yen).toBe(r.facts.express_refund_yen);
    if (r.options[0].kind === 'stay') expect(r.summary).toContain(`¥${r.facts.express_refund_yen.toLocaleString('en-US')}`);
    // a traveller who only cares about price keeps the train and takes the refund
    const thrifty = await proposeRebook({ ...booking, request: { ...req, priorities: { price: 1, speed: 0.1, sleep: 0.5, reliability: 0.1 } } }, { delayMin: 130 }, asleep, null);
    // ...or a free endorsed move that costs no more than staying (e.g. a Kodama booking moved to an earlier-arriving train)
    const tStay = thrifty.options.find((o) => o.kind === 'stay');
    expect(thrifty.options[0].deltaYen ?? 0).toBeLessThanOrEqual(tStay.deltaYen ?? 0);
    if (thrifty.options[0].kind === 'stay') expect(thrifty.summary).toContain(`¥${thrifty.facts.express_refund_yen.toLocaleString('en-US')}`);
  });
  it('cancellation: proposes another train, summary may say cancelled, LLM wording checked', async () => {
    const s = { json: async () => ({ summary: '{booked_train_name} is cancelled. Take {rec_train_name} at {rec_dep_time}; alarm {rec_wake_time}.' }) };
    const r = await proposeRebook(booking, { delayMin: 0, cancelled: true }, asleep, s);
    expect(r.source).toBe('llm');
    expect(r.options[0].kind).toBe('switch');
    expect(r.summary).toMatch(/is cancelled\. Take .+ at \d\d:\d\d; alarm \d\d:\d\d\.$/);
  });
});
