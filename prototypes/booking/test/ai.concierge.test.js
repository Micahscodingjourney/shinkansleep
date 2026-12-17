import { describe, it, expect } from 'vitest';
import { makeStubEngine, BASE_REQUEST } from './ai.stub-engine.js';
import {
  explainPlans, askConcierge, conciergeTools, routeQuestion, normalizePatch, applyRequestPatch, fujiTime, createRegistry,
  CONCIERGE_PROMPT_VERSION, EXPLAIN_PROMPT_VERSION,
} from '../ai/concierge.js';
import { checkGrounded } from '../ai/grounding.js';

const engine = makeStubEngine();
const planResult = engine.plan(BASE_REQUEST);
const sel = planResult.options[0];

/** Recorded fake: `script(prompt, opts)` decides what the "model" does, may call opts.tools. */
function fake(script, calls = []) {
  const s = async (input, opts) => ({ text: JSON.stringify(await s.json(input, opts)) });
  s.json = async (input, opts) => { calls.push({ input, opts }); return script(input, opts); };
  return s;
}
const tool = (opts, name) => opts.tools.find((t) => t.name === name);

describe('conciergeTools', () => {
  it('exposes the six read-only tools with schemas', () => {
    const tools = conciergeTools(engine, BASE_REQUEST, { planResult });
    expect(tools.map((t) => t.name)).toEqual(['search_trains', 'quote_fares', 'recommend_seats', 'delay_risk', 'wake_plan', 'plan_trip']);
    for (const t of tools) { expect(t.inputSchema.type).toBe('object'); expect(t.description.length).toBeGreaterThan(20); }
  });
  it('registers every number a tool returns as a prefixed fact', async () => {
    const registry = createRegistry();
    const tools = conciergeTools(engine, BASE_REQUEST, { planResult, registry });
    const r = await tool({ tools }, 'quote_fares').execute({ seat_class: 'green' });
    expect(r.ref).toBe('r1');
    expect(registry.facts.r1_smartex_price_total).toBe(r.quotes[0].total);
    const p = await tool({ tools }, 'plan_trip').execute({ patch: { depart_after_shift_min: 30 } });
    expect(p.patch_ref).toBe('r2');
    expect(registry.patches.r2.patch.departAfterMin).toBe(sel.train.depMin + 30);
    expect(registry.facts.r2_delta_sleep_min).toBeGreaterThan(0);
  });
  it('tool errors become small error objects, never throws into the model loop', async () => {
    const tools = conciergeTools(engine, BASE_REQUEST, { planResult });
    expect(await tool({ tools }, 'delay_risk').execute({ train_id: 'nope-1' })).toEqual({ error: 'unknown train_id' });
  });
  it('fujiTime interpolates the Mishima-Shin-Fuji passing time from the stop list', () => {
    const t = sel.train;
    const ft = fujiTime(t, engine);
    expect(ft).toBeGreaterThan(t.stops[1].depMin);
    expect(ft).toBeLessThan(t.stops[2].arrMin);
  });
});

describe('patches', () => {
  it('normalizes friendly patches and does arithmetic in code', () => {
    expect(normalizePatch({ depart_after_shift_min: 30 }, BASE_REQUEST, sel)).toEqual({ departAfterMin: sel.train.depMin + 30 });
    expect(normalizePatch({ seat_class: 'green', arrive_by: '10:00', bogus: 1 }, BASE_REQUEST, sel)).toEqual({ seatClass: 'green', arriveByMin: 600 });
    expect(normalizePatch({ seat_class: 'gran' }, BASE_REQUEST, sel)).toEqual({});
  });
  it('applies a patch without mutating the request', () => {
    const r = applyRequestPatch(BASE_REQUEST, { seatClass: 'green', prefs: { fuji: true } });
    expect(r.seatClass).toBe('green');
    expect(r.prefs.fuji).toBe(true);
    expect(BASE_REQUEST.seatClass).toBe('reserved');
    expect(BASE_REQUEST.prefs.fuji).toBeUndefined();
  });
});

describe('askConcierge: rules fallback (no sampler)', () => {
  it.each([
    ['is it worth paying for Green?', 'green'], ['グリーン車にする価値ある？', 'green'], ['what if I leave 30 minutes later?', 'shift'],
    ['30分遅く出たら？', 'shift'], ['anything cheaper?', 'cheaper'], ['can I see Fuji?', 'fuji'], ['will I be late?', 'risk'],
    ['when do I wake up?', 'wake'], ['I have a huge suitcase', 'luggage'], ['hello', 'unknown'],
  ])('routes "%s" -> %s', (q, kind) => expect(routeQuestion(q).kind).toBe(kind));

  it('"leave 30 minutes later" answers with real numbers and a one-tap patch', async () => {
    const r = await askConcierge('what if I leave 30 minutes later?', planResult, null, { engine });
    expect(r.source).toBe('rules');
    expect(r.proposedRequestPatch).toMatchObject({ departAfterMin: sel.train.depMin + 30 });
    expect(r.preview.dep >= engine.fmt(sel.train.depMin + 30)).toBe(true);
    expect(r.answer).toMatch(/more sleep/);
    expect(r.toolTrace.map((t) => t.tool)).toEqual(['plan_trip']);
  });
  it('"is Green worth it" quotes both classes and gives a verdict', async () => {
    const r = await askConcierge('is it worth paying for Green?', planResult, null, { engine });
    expect(r.answer).toMatch(/^Green on (Nozomi|Hikari) \d+ costs ¥[\d,]+ vs ¥[\d,]+ \(¥[\d,]+ more/);
    expect(['yes', 'no', 'depends']).toContain(r.verdict);
    expect(r.toolTrace.map((t) => t.tool)).toEqual(['quote_fares', 'quote_fares']);
  });
  it('answers in Japanese for Japanese questions', async () => {
    const r = await askConcierge('富士山は見える？', planResult, null, { engine });
    expect(r.answer).toMatch(/富士山はE席側/);
    expect(r.proposedRequestPatch).toEqual({ prefs: { fuji: true, window: true } });
  });
});

describe('askConcierge: LLM path with recorded fake sampler', () => {
  it('model calls plan_trip, answers with slots, offers the evaluated patch', async () => {
    const calls = [];
    const s = fake(async (prompt, opts) => {
      const r = await tool(opts, 'plan_trip').execute({ patch: { depart_after_shift_min: 30 } });
      return { answer: `Yes: {${r.ref}_1_train_name} at {${r.ref}_1_dep_time} lets you sleep {${r.ref}_delta_sleep_min} longer for {${r.ref}_1_price_total}.`, patch_ref: r.ref, patch_label: `Take {${r.ref}_1_train_name}`, verdict: 'yes' };
    }, calls);
    const r = await askConcierge('what if I leave 30 minutes later?', planResult, s, { engine });
    expect(r.source).toBe('llm');
    expect(r.answer).toMatch(/^Yes: (Nozomi|Hikari) \d+ at \d\d:\d\d lets you sleep 30 min longer for ¥[\d,]+\.$/);
    expect(r.proposedRequestPatch).toMatchObject({ departAfterMin: sel.train.depMin + 30 });
    expect(r.patchLabel).toMatch(/^Take /);
    expect(calls[0].opts.modelTier).toBe('default');
    expect(calls[0].input).toContain(CONCIERGE_PROMPT_VERSION);
    expect(calls[0].opts.tools).toHaveLength(6);
  });
  it('raw number in the model answer -> rejected -> rules fallback', async () => {
    const s = fake(async () => ({ answer: 'Take the 07:40 Nozomi, it saves ¥500.', patch_ref: null }));
    const r = await askConcierge('what if I leave 30 minutes later?', planResult, s, { engine });
    expect(r.source).toBe('rules');
    expect(r.diagnostics.join()).toMatch(/raw-number/);
  });
  it('invented patch_ref -> rejected', async () => {
    const s = fake(async () => ({ answer: 'Switch to {sel_train_name}.', patch_ref: 'r9' }));
    const r = await askConcierge('later?', planResult, s, { engine });
    expect(r.source).toBe('rules');
    expect(r.diagnostics.join()).toMatch(/never evaluated/);
  });
  it('unknown slot or forbidden claim -> rejected', async () => {
    for (const answer of ['It costs {r1_price_totl}.', 'Take {sel_train_name}, guaranteed on time.']) {
      const s = fake(async () => ({ answer }));
      const r = await askConcierge('will I be late?', planResult, s, { engine });
      expect(r.source).toBe('rules');
    }
  });
  it('sampler rejection -> rules', async () => {
    const s = fake(async () => { throw { code: 'rate_limited' }; });
    const r = await askConcierge('is Green worth it?', planResult, s, { engine });
    expect(r.source).toBe('rules');
    expect(r.diagnostics).toEqual(['llm-error:rate_limited']);
  });
  it('green verdict via tools stays grounded', async () => {
    const s = fake(async (p, opts) => {
      const g = await tool(opts, 'quote_fares').execute({ seat_class: 'green' });
      const rq = await tool(opts, 'quote_fares').execute({ seat_class: 'reserved' });
      return { answer: `Green is {${g.ref}_best_price_total} vs {${rq.ref}_best_price_total}; for a ride of {${g.ref}_ride_min} it is worth it if you want to sleep.`, verdict: 'depends' };
    });
    const r = await askConcierge('is Green worth it?', planResult, s, { engine });
    expect(r.source).toBe('llm');
    expect(r.verdict).toBe('depends');
    expect(r.answer).toMatch(/2 h 15 min|2 h 40 min/);
  });
});

describe('explainPlans', () => {
  it('rules: one grounded sentence per option plus a headline', async () => {
    const r = await explainPlans(planResult, null, { engine });
    expect(r.source).toBe('rules');
    expect(Object.keys(r.perOption)).toEqual(planResult.options.map((o) => o.id));
    for (const o of planResult.options) {
      expect(r.perOption[o.id].length).toBeGreaterThan(5);
      expect(checkGrounded(r.perOption[o.id], r.facts[o.id], { allowedStations: ['mishima', 'shin-fuji'] })).toEqual({ ok: true, violations: [] });
    }
    expect(r.headline).toMatch(/ways from Tokyo to Kyoto/);
  });
  it('llm: valid templates are used, a bad one falls back per option (mixed)', async () => {
    const [a, b] = planResult.options;
    const calls = [];
    const s = fake(async () => ({
      headline: 'Sleep in: the latest alarm is {latest_wake_time}.',
      per_option: { [a.id]: 'Leaves {dep_time}; alarm at {wake_time}.', [b.id]: 'Leaves at 7:20, trust me.' },
    }), calls);
    const r = await explainPlans(planResult, s, { engine });
    expect(r.source).toBe('mixed');
    expect(r.perOption[a.id]).toBe(`Leaves ${a.facts.dep_time}; alarm at ${a.facts.wake_time}.`);
    expect(r.perOption[b.id]).not.toMatch(/trust me/);
    expect(r.headline).toMatch(/^Sleep in: the latest alarm is \d\d:\d\d\.$/);
    expect(calls[0].opts.modelTier).toBe('quick');
    expect(calls[0].input).toContain(EXPLAIN_PROMPT_VERSION);
    expect(r.diagnostics.join()).toMatch(/raw-number/);
  });
  it('llm failure -> rules', async () => {
    const s = fake(async () => { throw { code: 'not_granted' }; });
    const r = await explainPlans(planResult, s, { engine, cache: false });
    expect(r.source).toBe('rules');
  });
});

describe('suggestQuestions', async () => {
  const { suggestQuestions } = await import('../ai/concierge.js');
  it('offers context-aware chips, only where the data makes them interesting', () => {
    const chips = suggestQuestions(planResult, { engine });
    const ids = chips.map((c) => c.id);
    expect(ids).toContain('fuji');
    expect(ids).toContain('green');
    expect(chips.length).toBeLessThanOrEqual(4);
    const withDeadline = suggestQuestions({ ...planResult, request: { ...BASE_REQUEST, arriveByMin: 600 } }, { engine });
    expect(withDeadline.find((c) => c.id === 'risk').question).toBe('Will I make it by 10:00?');
    const greenFuji = suggestQuestions({ ...planResult, request: { ...BASE_REQUEST, seatClass: 'green', prefs: { fuji: true } } }, { engine, lang: 'ja' });
    expect(greenFuji.map((c) => c.id)).not.toContain('fuji');
    expect(greenFuji.map((c) => c.id)).not.toContain('green');
  });
  it('every chip routes to a concierge handler', () => {
    for (const c of suggestQuestions(planResult, { engine, max: 10 })) expect(routeQuestion(c.question).kind).toBe(c.kind);
    for (const c of suggestQuestions(planResult, { engine, max: 10, lang: 'ja' })) expect(routeQuestion(c.question).kind).toBe(c.kind);
  });
});
