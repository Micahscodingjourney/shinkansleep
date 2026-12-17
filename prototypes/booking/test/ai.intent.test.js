import { describe, it, expect, beforeEach } from 'vitest';
import golden from '../ai/evals/intents.golden.json' with { type: 'json' };
import {
  parseIntentFallback, resolveIntent, understand, intentPrompt, resolveDatePhrase, parseTimePhrase, validateDraft,
  INTENT_PROMPT_VERSION, INTENT_SCHEMA, _clearIntentCache,
} from '../ai/intent.js';

const get = (o, p) => p.split('.').reduce((a, k) => (a == null ? undefined : a[k]), o);
const matches = (got, want) => (want === 'high' ? got >= 0.8 : want === null ? got == null : JSON.stringify(got) === JSON.stringify(want));

/** Scores a list of cases with a parse function -> { total, correct, failures } */
function score(parse) {
  let total = 0;
  let correct = 0;
  const failures = [];
  for (const c of golden.cases) {
    const { request } = parse(c);
    for (const [k, want] of Object.entries(c.expect)) {
      total++;
      const got = get(request, k);
      if (matches(got, want)) correct++;
      else failures.push(`${c.id} ${k}: want ${JSON.stringify(want)} got ${JSON.stringify(got)}`);
    }
  }
  return { total, correct, failures, accuracy: correct / total };
}

/** Recorded-fake sampler: returns canned answers keyed by a substring of the user text in the prompt. */
function fakeSampler(table, calls = []) {
  const s = async (input, opts) => ({ text: JSON.stringify(await s.json(input, opts)) });
  s.json = async (input, opts) => {
    calls.push({ input, opts });
    const prompt = typeof input === 'string' ? input : input.at(-1).content;
    const userLine = prompt.split('\n').filter((l) => l.startsWith('Input: ')).at(-1) || '';
    for (const [needle, out] of table) {
      if (userLine.includes(needle)) {
        if (out instanceof Error || (out && out.code)) throw out;
        return typeof out === 'function' ? out() : out;
      }
    }
    throw { code: 'no_recording' };
  };
  return s;
}

const blank = { from: null, to: null, date: null, depart_after: null, depart_before: null, arrive_by: null, arrive_by_is_event: null, adults: null, children: null, seat_class: null, budget_yen: null, home: null, destination_place: null, prefs: {}, priorities: {}, return: null, notes: null };

describe('golden set (rules fallback + resolveIntent)', () => {
  it('has >= 40 bilingual cases', () => {
    expect(golden.cases.length).toBeGreaterThanOrEqual(40);
    expect(golden.cases.some((c) => /[\u3040-\u30ff\u4e00-\u9fff]/.test(c.text))).toBe(true);
  });
  it('reaches >= 90% field accuracy', () => {
    const r = score((c) => resolveIntent(parseIntentFallback(c.text, c.ctx), c.ctx));
    // eslint-disable-next-line no-console
    console.log(`[golden] rules field accuracy ${(r.accuracy * 100).toFixed(1)}% (${r.correct}/${r.total})`, r.failures);
    expect(r.accuracy).toBeGreaterThanOrEqual(0.9);
  });
  it('is fully deterministic', () => {
    const a = golden.cases.map((c) => JSON.stringify(resolveIntent(parseIntentFallback(c.text, c.ctx), c.ctx)));
    const b = golden.cases.map((c) => JSON.stringify(resolveIntent(parseIntentFallback(c.text, c.ctx), c.ctx)));
    expect(a).toEqual(b);
  });
});

describe('dates and times are resolved in code', () => {
  const thu = '2026-12-17';
  it.each([
    ['this Saturday', '2026-12-19'], ['Saturday', '2026-12-19'], ['next Saturday', '2026-12-26'], ['tomorrow', '2026-12-18'],
    ['明日', '2026-12-18'], ['明後日', '2026-12-19'], ['来週金曜', '2026-12-25'], ['今週の土曜日', '2026-12-19'],
    ['12/31', '2026-12-31'], ['Jan 3', '2027-01-03'], ['1月2日', '2027-01-02'], ['in 3 days', '2026-12-20'],
    ['this weekend', '2026-12-19'], ['Thursday', '2026-12-17'], ['next Thursday', '2026-12-24'], ['new year', '2027-01-01'],
  ])('%s -> %s', (phrase, want) => {
    expect(resolveDatePhrase(phrase, thu).date).toBe(want);
  });
  it('resolves a return weekday relative to the outbound date', () => {
    expect(resolveDatePhrase('Sunday', thu, '2026-12-19').date).toBe('2026-12-20');
  });
  it.each([
    ['10', 600], ['10:30', 630], ['3pm', 900], ['10時', 600], ['10時半', 630], ['午後3時', 900], ['夜8時', 1200], ['8 night', 1200], ['morning', 360], ['朝', 360],
  ])('time %s -> %i', (p, want) => {
    expect(parseTimePhrase(p).min).toBe(want);
  });
});

describe('resolveIntent rules', () => {
  const ctx = { today: '2026-12-17' };
  it('subtracts a buffer for meetings and keeps arithmetic out of the model', () => {
    const r = resolveIntent({ ...blank, to: 'Kyoto', arrive_by: '10:00', arrive_by_is_event: true }, ctx);
    expect(r.request.arriveByMin).toBe(585);
  });
  it('POI implies the destination station and last mile', () => {
    const r = resolveIntent({ ...blank, destination_place: 'Fushimi Inari' }, ctx);
    expect(r.request.toId).toBe('kyoto');
    expect(r.request.destPlaceId).toBe('fushimi-inari');
  });
  it('downgrades Gran Class with an issue, drops Fuji when the route does not pass it', () => {
    const r = resolveIntent({ ...blank, from: 'Shin-Osaka', to: 'Hakata', seat_class: 'gran', prefs: { fuji: true } }, ctx);
    expect(r.request.seatClass).toBe('green');
    expect(r.request.prefs.fuji).toBeUndefined();
    expect(r.issues.map((i) => i.field)).toEqual(expect.arrayContaining(['seatClass', 'prefs.fuji']));
  });
  it('flags same origin/destination and unknown names', () => {
    expect(resolveIntent({ ...blank, from: 'Kyoto', to: 'Kyoto' }, ctx).issues[0].field).toBe('toId');
    const r = resolveIntent({ ...blank, to: 'Atlantis' }, ctx);
    expect(r.request.toId).toBeNull();
    expect(r.issues.some((i) => /Atlantis/.test(i.message))).toBe(true);
  });
  it('oversized baggage forces a reserved seat', () => {
    const r = resolveIntent({ ...blank, to: 'Kyoto', seat_class: 'nonreserved', prefs: { oversized: true } }, ctx);
    expect(r.request.seatClass).toBe('reserved');
  });
  it('today: never departs in the past', () => {
    const r = resolveIntent({ ...blank, to: 'Kyoto', date: 'today', depart_after: '08:00' }, { today: '2026-12-17', nowMin: 600 });
    expect(r.request.departAfterMin).toBe(615);
  });
  it('uses the default home for first mile', () => {
    const r = resolveIntent({ ...blank, to: 'Kyoto' }, { ...ctx, defaultHomeId: 'shibuya' });
    expect(r.request.homePlaceId).toBe('shibuya');
    expect(r.request.fromId).toBe('tokyo');
  });
});

describe('understand(): LLM path with recorded fake sampler', () => {
  const ctx = { today: '2026-12-17', nowMin: 8 * 60 };
  beforeEach(() => _clearIntentCache());

  it('null sampler -> rules', async () => {
    const r = await understand('Kyoto tomorrow', ctx, null);
    expect(r.source).toBe('rules');
    expect(r.request.toId).toBe('kyoto');
  });

  it('valid model output -> llm, quick tier, versioned few-shot prompt', async () => {
    const calls = [];
    const s = fakeSampler([['meeting near Kyoto', { ...blank, to: 'Kyoto', arrive_by: '10:00', arrive_by_is_event: true, priorities: { price: 1, sleep: 1 } }]], calls);
    const r = await understand('I have a meeting near Kyoto Station at 10, cheapest way, I hate early mornings', ctx, s);
    expect(r.source).toBe('llm');
    expect(r.request).toMatchObject({ toId: 'kyoto', arriveByMin: 585 });
    expect(r.request.priorities).toMatchObject({ price: 1, sleep: 1 });
    expect(calls[0].opts.modelTier).toBe('quick');
    expect(calls[0].input).toContain(INTENT_PROMPT_VERSION);
    expect(calls[0].input).toContain('Thursday 2026-12-17');
    expect(calls[0].input.match(/Input: /g).length).toBeGreaterThanOrEqual(4); // few-shot
  });

  it('merges: rules fill what the model missed (oversized, passengers)', async () => {
    const s = fakeSampler([['suitcase', { ...blank, to: 'Kyoto', date: 'Saturday' }]]);
    const r = await understand('Kyoto Saturday, 2 adults 1 kid, with a big suitcase', ctx, s);
    expect(r.source).toBe('llm');
    expect(r.request.prefs.oversized).toBe(true);
    expect(r.request.passengers).toEqual({ adults: 2, children: 1 });
    expect(r.request.date).toBe('2026-12-19');
  });

  it('hallucinated station -> replaced by the rules value', async () => {
    const s = fakeSampler([['Kyoto', { ...blank, to: 'Kyotopolis Central', date: 'tomorrow' }]]);
    const r = await understand('Kyoto tomorrow', ctx, s);
    expect(r.request.toId).toBe('kyoto');
    expect(r.diagnostics.some((d) => d.startsWith('llm-unknown-to'))).toBe(true);
  });

  it('model-computed ISO date the user never said -> code resolves the phrase instead', async () => {
    const s = fakeSampler([['this Saturday', { ...blank, to: 'Kyoto', date: '2026-12-26' }]]);
    const r = await understand('Kyoto this Saturday', ctx, s);
    expect(r.request.date).toBe('2026-12-19');
    expect(r.diagnostics.some((d) => d.startsWith('llm-computed-date'))).toBe(true);
  });

  it.each([
    ['malformed: array', ['not', 'an', 'object']],
    ['malformed: impossible passenger count', { ...blank, to: 'Kyoto', adults: 99 }],
    ['malformed: null', null],
  ])('%s -> rules fallback', async (_, out) => {
    const s = fakeSampler([['Kyoto', out]]);
    const r = await understand('Kyoto tomorrow 2 adults', ctx, s);
    expect(r.source).toBe('rules');
    expect(r.request.toId).toBe('kyoto');
    expect(r.request.passengers.adults).toBe(2);
    expect(r.diagnostics[0]).toMatch(/^llm-invalid/);
  });

  it('sampler rejection (rate_limited / not_granted) -> rules', async () => {
    for (const code of ['rate_limited', 'not_granted']) {
      const s = fakeSampler([['Kyoto', { code }]]);
      const r = await understand('Kyoto tomorrow', ctx, s);
      expect(r.source).toBe('rules');
      expect(r.diagnostics[0]).toBe(`llm-error:${code}`);
    }
  });

  it('timeout -> rules, and onRules fires before the model answers', async () => {
    const slow = { json: () => new Promise((res) => setTimeout(() => res({ ...blank, to: 'Nagoya' }), 200)) };
    let early = null;
    const r = await understand('Kyoto tomorrow', ctx, slow, { timeoutMs: 20, onRules: (x) => { early = x; } });
    expect(early.request.toId).toBe('kyoto');
    expect(r.source).toBe('rules');
    expect(r.diagnostics[0]).toBe('llm-error:timeout');
  });

  it('works with a text-only sampler (JSON in a code fence)', async () => {
    const s = async () => ({ text: '```json\n' + JSON.stringify({ ...blank, to: '京都', date: '明日' }) + '\n```' });
    const r = await understand('明日 京都', ctx, s);
    expect(r.source).toBe('llm');
    expect(r.request).toMatchObject({ toId: 'kyoto', date: '2026-12-18' });
  });

  it('caches identical requests', async () => {
    const calls = [];
    const s = fakeSampler([['Kyoto', { ...blank, to: 'Kyoto' }]], calls);
    await understand('Kyoto tomorrow', ctx, s);
    await understand('kyoto  tomorrow', ctx, s);
    expect(calls.length).toBe(1);
  });

  it('LLM path on the golden set with a perfect-copy model keeps >= 90% (merge never hurts)', async () => {
    // A model that copies nothing (all nulls) must not make the result worse than the rules.
    const s = { json: async () => ({ ...blank }) };
    let total = 0;
    let correct = 0;
    for (const c of golden.cases) {
      const r = await understand(c.text, c.ctx, s, { cache: false });
      for (const [k, want] of Object.entries(c.expect)) { total++; if (matches(get(r.request, k), want)) correct++; }
    }
    expect(correct / total).toBeGreaterThanOrEqual(0.9);
  });

  it('adversarial model (hallucinated names, computed dates, junk times) cannot drag the golden set below 97%', async () => {
    const s = { json: async () => ({ ...blank, from: 'Tokyo Central Spaceport', to: 'Kyotopolis', date: '2026-12-31', depart_after: 'whenever', arrive_by: 'soonish', home: 'Narnia', destination_place: 'Atlantis' }) };
    let total = 0;
    let correct = 0;
    for (const c of golden.cases) {
      const r = await understand(c.text, c.ctx, s, { cache: false });
      for (const [k, want] of Object.entries(c.expect)) { total++; if (matches(get(r.request, k), want)) correct++; }
    }
    // eslint-disable-next-line no-console
    console.log(`[golden] adversarial-model field accuracy ${((correct / total) * 100).toFixed(1)}%`);
    expect(correct / total).toBeGreaterThanOrEqual(0.97);
  });

  it('validateDraft and schema agree on fields', () => {
    const d = validateDraft({ ...blank, to: 'Kyoto', extra: 'ignored' });
    expect(Object.keys(d).sort()).toEqual(Object.keys(INTENT_SCHEMA.properties).sort());
    expect(intentPrompt('x', ctx)).toContain('Output ONLY the JSON object');
  });
});
