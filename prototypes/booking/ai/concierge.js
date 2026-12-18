// Trip concierge: grounded plan explanations and tool-using follow-up answers.
//
// Not a chat window. Two jobs:
//   explainPlans  one sentence per plan option ("why this one"), written by the model as a slot
//                 template over that option's facts, filled and grounding-checked in code.
//   askConcierge  a short follow-up ("is Green worth it?", "what if I leave 30 min later?") that the
//                 model answers by calling read-only engine tools. Every tool result is registered as
//                 facts (r1_price_total ...) so the answer is still a slot template; what-if answers
//                 come with a one-tap patch the model can only reference by the tool call that
//                 evaluated it (patch_ref), never invent.
// Both have deterministic fallbacks that call the very same tools.

import * as defaultEngine from '../engine/index.js';
import { renderGrounded, fillSlots, slotsOf, formatFact } from './grounding.js';
import { parseJsonLoose, withTimeout } from './intent.js';

export const CONCIERGE_PROMPT_VERSION = 'concierge-v2';
export const EXPLAIN_PROMPT_VERSION = 'explain-v2';

const fmtTime = (min) => {
  if (min == null || !isFinite(min)) return null;
  const t = ((Math.round(min) % 1440) + 1440) % 1440;
  return `${String(Math.floor(t / 60)).padStart(2, '0')}:${String(t % 60).padStart(2, '0')}`;
};
const isJa = (s) => /[\u3040-\u30ff\u4e00-\u9fff]/.test(String(s || ''));
const safeStation = (engine, id) => { try { return engine.stationById?.(id) || null; } catch { return null; } };
const STATION_NAME = (engine, id) => safeStation(engine, id)?.en || id;

// ---------------------------------------------------------------------------------------------
// Facts for one option (engine facts first, derived from fields when the engine left one out)

/** Option -> flat facts. Uses option.facts and fills gaps from the option's own fields. */
export function optionFacts(option, engine = defaultEngine) {
  const f = { ...(option?.facts || {}) };
  const t = option?.train;
  const set = (k, v) => { if (f[k] == null && v != null && v !== '') f[k] = v; };
  if (t) {
    set('train_name', t.name);
    set('dep_time', fmtTime(t.depMin));
    set('arr_time', fmtTime(t.arrMin));
    set('duration_min', t.durationMin ?? (t.arrMin != null && t.depMin != null ? t.arrMin - t.depMin : null));
  }
  const q = option?.quote;
  if (q) {
    set('price_total', q.total);
    set('product_name', q.productName);
  }
  const w = option?.wake;
  if (w) {
    set('wake_time', fmtTime(w.wakeMin));
    set('leave_time', fmtTime(w.leaveMin));
  }
  if (option?.seats?.seatIds?.length) set('seat_ids', option.seats.seatIds.join(', '));
  if (option?.risk) {
    if (option.risk.p10 != null) set('p_late_10', Math.round(option.risk.p10 * 100));
    if (option.risk.p30 != null) set('p_late_30', Math.round(option.risk.p30 * 100));
  }
  if (option?.arriveAtDestMin != null) set('arrive_dest_time', fmtTime(option.arriveAtDestMin));
  return f;
}

/** Facts relating options to each other (comparisons the model likes to make). Computed here. */
function comparativeFacts(options, engine) {
  const out = options.map(() => ({}));
  if (!options.length) return out;
  const price = (o) => o.quote?.total;
  const wake = (o) => o.wake?.wakeMin;
  const arr = (o) => o.arriveAtDestMin ?? o.train?.arrMin;
  const cheapest = Math.min(...options.map(price).filter((x) => x != null));
  const earliestWake = Math.min(...options.map(wake).filter((x) => x != null));
  const earliestArr = Math.min(...options.map(arr).filter((x) => x != null));
  options.forEach((o, i) => {
    out[i].late_threshold_min = 10;
    if (price(o) != null && isFinite(cheapest) && price(o) > cheapest) out[i].more_than_cheapest_yen = price(o) - cheapest;
    if (wake(o) != null && isFinite(earliestWake) && wake(o) > earliestWake) out[i].extra_sleep_vs_earliest_min = wake(o) - earliestWake;
    if (arr(o) != null && isFinite(earliestArr) && arr(o) > earliestArr) out[i].later_than_fastest_min = arr(o) - earliestArr;
  });
  return out;
}

// ---------------------------------------------------------------------------------------------
// Fallback templates (also the reference style the model is shown)

const LABEL_TEMPLATES = {
  en: {
    cheapest: ['Cheapest: {product_name} at {price_total}, {saving_vs_standard} less than a standard ticket.', 'Cheapest: {product_name} at {price_total}.'],
    'most-sleep': ['Leaves {dep_time}, so you can sleep until {wake_time}, {sleep_gain_min} more than the earliest plan.', 'Leaves {dep_time}, so you can sleep until {wake_time}.', 'Sleep until {wake_time}: the latest alarm of these plans.'],
    fastest: ['Fastest: {train_name} gets you there at {arrive_dest_time}.', 'Fastest: {train_name} arrives {arr_time}.'],
    fuji: ['Fuji-side seat {seat_ids} on {train_name}; look out between Mishima and Shin-Fuji.', 'Mt Fuji side seat on {train_name}.'],
    safest: ['Most reliable: {p_late_10} chance of a delay of {late_threshold_min} or more, arriving {arr_time}.', 'Most reliable choice, arriving {arr_time}.'],
    balanced: ['Good balance: {train_name} at {dep_time}, {price_total}, alarm at {wake_time}.', 'Good balance: {train_name} at {dep_time} for {price_total}.'],
    default: [
      'Leaves {dep_time}: alarm {wake_time}, {extra_sleep_vs_earliest_min} more sleep than the earliest plan for {more_than_cheapest_yen} more than the cheapest.',
      '{train_name} at {dep_time}, arrives {arr_time}, {price_total}.', '{train_name} at {dep_time}.',
    ],
  },
  ja: {
    cheapest: ['最安：{product_name}で{price_total}、通常のきっぷより{saving_vs_standard}お得。', '最安：{product_name}で{price_total}。'],
    'most-sleep': ['{dep_time}発なので{wake_time}まで眠れます（最も早いプランより{sleep_gain_min}長く）。', '{dep_time}発なので{wake_time}まで眠れます。'],
    fastest: ['最速：{train_name}で{arrive_dest_time}に到着。', '最速：{train_name}は{arr_time}着。'],
    fuji: ['{train_name}の富士山側の席{seat_ids}。三島〜新富士の間で見えます。', '{train_name}の富士山側の席。'],
    safest: ['遅れにくい：{late_threshold_min}以上遅れる確率は{p_late_10}、{arr_time}着。', '遅れにくい選択、{arr_time}着。'],
    balanced: ['バランス型：{train_name} {dep_time}発、{price_total}、起床{wake_time}。', 'バランス型：{train_name} {dep_time}発、{price_total}。'],
    default: [
      '{dep_time}発：起床{wake_time}、最も早いプランより{extra_sleep_vs_earliest_min}長く眠れて、最安より{more_than_cheapest_yen}高いだけ。',
      '{train_name} {dep_time}発、{arr_time}着、{price_total}。', '{train_name} {dep_time}発。',
    ],
  },
};

function templateFor(option, facts, lang) {
  const set = LABEL_TEMPLATES[lang] || LABEL_TEMPLATES.en;
  const labels = [...(option.labels || []), 'default'];
  for (const label of labels) {
    for (const tpl of set[label] || []) {
      if (slotsOf(tpl).every((k) => facts[k] != null && facts[k] !== '' && facts[k] !== 0)) {
        const r = renderGrounded(tpl, facts, { lang, allowedStations: ALL_FUJI_STATIONS });
        if (r.ok) return r.text;
      }
    }
  }
  return lang === 'ja' ? `${facts.train_name || ''}`.trim() : `${facts.train_name || 'This train'}`;
}
const ALL_FUJI_STATIONS = ['mishima', 'shin-fuji'];

// ---------------------------------------------------------------------------------------------
// explainPlans

const _explainCache = new Map();

/**
 * One grounded sentence per option plus a headline.
 * @param {{ request, options: object[] }} planResult
 * @param {*} sampler
 * @param {{ lang?: 'en'|'ja', engine?: object, timeoutMs?: number, cache?: boolean }} [opts]
 * @returns {Promise<{ headline: string, perOption: Object<string,string>, source: 'llm'|'rules'|'mixed', diagnostics: string[] }>}
 */
export async function explainPlans(planResult, sampler, opts = {}) {
  const engine = opts.engine || defaultEngine;
  const lang = opts.lang || 'en';
  const options = planResult?.options || [];
  const comps = comparativeFacts(options, engine);
  const factsById = {};
  options.forEach((o, i) => { factsById[o.id] = { ...optionFacts(o, engine), ...comps[i] }; });
  const headFacts = headlineFacts(planResult, engine);
  const allowedStations = requestStations(planResult?.request);

  const fallback = () => ({
    headline: fallbackHeadline(planResult, headFacts, lang),
    perOption: Object.fromEntries(options.map((o) => [o.id, templateFor(o, factsById[o.id], lang)])),
  });
  if (!sampler || !options.length) return { ...fallback(), source: 'rules', diagnostics: sampler ? [] : ['no-sampler'], facts: factsById, headlineFacts: headFacts };

  const key = `${EXPLAIN_PROMPT_VERSION}|${lang}|${JSON.stringify(factsById)}|${JSON.stringify(headFacts)}`;
  let raw;
  try {
    if (opts.cache !== false && _explainCache.has(key)) raw = _explainCache.get(key);
    else {
      raw = await withTimeout(callJson(sampler, explainPrompt(planResult, factsById, headFacts, lang), { modelTier: 'quick' }), opts.timeoutMs ?? 8000);
      _explainCache.set(key, raw);
      if (_explainCache.size > 30) _explainCache.delete(_explainCache.keys().next().value);
    }
  } catch (e) {
    return { ...fallback(), source: 'rules', diagnostics: [`llm-error:${e?.code || e?.message || e}`], facts: factsById, headlineFacts: headFacts };
  }
  const fb = fallback();
  const diagnostics = [];
  const perOption = {};
  let used = 0;
  for (const o of options) {
    const tpl = raw?.per_option?.[o.id];
    const r = typeof tpl === 'string' ? renderGrounded(tpl, factsById[o.id], { lang, allowedStations: [...allowedStations, ...ALL_FUJI_STATIONS], maxLength: 200 }) : { ok: false, violations: ['missing'] };
    if (r.ok) { perOption[o.id] = r.text; used++; }
    else { perOption[o.id] = fb.perOption[o.id]; diagnostics.push(`option ${o.id}: ${r.violations.join(';')}`); }
  }
  let headline = fb.headline;
  if (typeof raw?.headline === 'string') {
    const r = renderGrounded(raw.headline, headFacts, { lang, allowedStations, maxLength: 160 });
    if (r.ok) { headline = r.text; used++; }
    else diagnostics.push(`headline: ${r.violations.join(';')}`);
  }
  const source = used === options.length + 1 ? 'llm' : used === 0 ? 'rules' : 'mixed';
  return { headline, perOption, source, diagnostics, facts: factsById, headlineFacts: headFacts, promptVersion: EXPLAIN_PROMPT_VERSION };
}

function headlineFacts(planResult, engine) {
  const req = planResult?.request || {};
  const opts = planResult?.options || [];
  const f = {
    from_name: STATION_NAME(engine, req.fromId),
    to_name: STATION_NAME(engine, req.toId),
    n_options: opts.length,
  };
  const prices = opts.map((o) => o.quote?.total).filter((x) => x != null);
  if (prices.length) { f.cheapest_price = Math.min(...prices); f.priciest_price = Math.max(...prices); }
  const wakes = opts.map((o) => o.wake?.wakeMin).filter((x) => x != null);
  if (wakes.length) { f.latest_wake_time = fmtTime(Math.max(...wakes)); f.earliest_wake_time = fmtTime(Math.min(...wakes)); }
  if (wakes.length > 1) f.sleep_range_min = Math.max(...wakes) - Math.min(...wakes);
  if (req.arriveByMin != null) f.arrive_by_time = fmtTime(req.arriveByMin);
  return f;
}

function fallbackHeadline(planResult, f, lang) {
  const tpls = lang === 'ja'
    ? ['{from_name}→{to_name}：{n_options}つのプラン、{cheapest_price}から。最も遅い起床は{latest_wake_time}。', '{from_name}→{to_name}：{n_options}つのプラン。']
    : ['{n_options} ways from {from_name} to {to_name}, from {cheapest_price}; the latest alarm is {latest_wake_time}.', '{n_options} ways from {from_name} to {to_name}.'];
  for (const t of tpls) {
    if (slotsOf(t).every((k) => f[k] != null)) {
      try { return fillSlots(t, f, { lang }); } catch { /* next */ }
    }
  }
  return '';
}

function requestStations(req) {
  return [req?.fromId, req?.toId].filter(Boolean);
}

function explainPrompt(planResult, factsById, headFacts, lang) {
  const ids = Object.keys(factsById);
  const opts = (planResult.options || []).map((o) => ({ id: o.id, labels: o.labels, facts: factsById[o.id] }));
  const example = lang === 'ja'
    ? { headline: '{from_name}から{to_name}へ、{n_options}つのプラン。最も遅い起床は{latest_wake_time}。', per_option: { opt1: '{dep_time}発なので{wake_time}まで眠れます。' } }
    : { headline: '{n_options} ways to {to_name}; the latest alarm is {latest_wake_time}.', per_option: { opt1: 'Leaves {dep_time}, so you can sleep until {wake_time}, {sleep_gain_min} more than the earliest plan.' } };
  return [
    `You write the one-line "why" for each Shinkansen plan option in a booking app. promptVersion=${EXPLAIN_PROMPT_VERSION}. Language: ${lang === 'ja' ? 'Japanese' : 'English'}.`,
    'RULES: Write templates, not final text. Never write a digit, number word, time, price or percentage yourself:',
    'insert facts only as {fact_key} slots, using keys from that option\'s facts (headline: from headline_facts). Code fills and checks them; any raw number rejects your sentence.',
    'Each sentence: at most 25 words, says why someone would pick THIS option over the others (use its labels and the comparative facts more_than_cheapest_yen, extra_sleep_vs_earliest_min, later_than_fastest_min when present).',
    'Speak to a sleepy traveller: lead with what they gain (sleep, money, time, view, safety). No promises or guarantees.',
    'Output JSON only: {"headline": string, "per_option": {"<option id>": string}} with every option id: ' + JSON.stringify(ids) + '.',
    'Example of the style: ' + JSON.stringify(example),
    '',
    'headline_facts: ' + JSON.stringify(headFacts),
    'options: ' + JSON.stringify(opts),
  ].join('\n');
}

// ---------------------------------------------------------------------------------------------
// Tools

const PATCH_INPUT_SCHEMA = {
  type: 'object',
  properties: {
    date: { type: 'string', description: 'YYYY-MM-DD' },
    depart_after: { type: 'string', description: 'HH:MM' },
    depart_after_shift_min: { type: 'integer', description: 'leave N minutes later (negative = earlier) than the currently selected train' },
    arrive_by: { type: 'string', description: 'HH:MM' },
    seat_class: { enum: ['nonreserved', 'reserved', 'green'] },
    adults: { type: 'integer' }, children: { type: 'integer' },
    budget_yen: { type: 'integer' },
    prefs: { type: 'object' },
    priorities: { type: 'object', description: 'price/sleep/speed/comfort/reliability 0..1' },
  },
};

/**
 * Creates the fact registry shared by tools and the answer checker.
 * @returns {{ facts: object, patches: object, trace: object[], next: (name) => string }}
 */
export function createRegistry() {
  let n = 0;
  return { facts: {}, patches: {}, trace: [], next() { n += 1; return `r${n}`; } };
}

/**
 * Read-only tools over the engine for one trip. Each result carries `ref` and `facts` (keys
 * prefixed by the ref) that the model may use as {slots}.
 * @param {object} engine engine module (engine/index.js)
 * @param {object} request TripRequest
 * @param {{ planResult?: object, selectedId?: string, registry?: object }} [ctx]
 */
export function conciergeTools(engine, request, ctx = {}) {
  engine = engine || defaultEngine;
  const reg = ctx.registry || createRegistry();
  const selected = selectedOption(ctx.planResult, ctx.selectedId);
  const findTrain = (id) => {
    if (!id) return selected?.train || null;
    const fromPlan = (ctx.planResult?.options || []).map((o) => o.train).find((t) => t?.id === id);
    return fromPlan || engine.trainById?.(request.date, id) || (engine.trainsBetween?.(request.date, request.fromId, request.toId) || []).find((t) => t.id === id) || null;
  };
  const record = (name, input, ref, facts, data) => {
    Object.assign(reg.facts, facts);
    reg.trace.push({ tool: name, input, ref });
    return { ref, facts, ...data };
  };

  const tools = [
    {
      name: 'search_trains',
      description: 'List trains for this trip (same stations) on a date and time window. Returns train ids, names, departure/arrival times.',
      inputSchema: { type: 'object', properties: { date: { type: 'string' }, depart_after: { type: 'string', description: 'HH:MM' }, arrive_by: { type: 'string', description: 'HH:MM' }, limit: { type: 'integer' } } },
      execute(input = {}) {
        const date = validDate(input.date) || request.date;
        const after = hhmm(input.depart_after) ?? request.departAfterMin ?? 0;
        let trains = engine.trainsBetween(date, request.fromId, request.toId, { afterMin: after }) || [];
        const by = hhmm(input.arrive_by);
        if (by != null) trains = trains.filter((t) => t.arrMin <= by);
        trains = trains.slice(0, Math.min(8, Math.max(1, input.limit || 6)));
        const ref = reg.next();
        const facts = {};
        const list = trains.map((t, i) => {
          const k = `${ref}_${i + 1}`;
          facts[`${k}_train_name`] = t.name;
          facts[`${k}_dep_time`] = fmtTime(t.depMin);
          facts[`${k}_arr_time`] = fmtTime(t.arrMin);
          facts[`${k}_duration_min`] = t.durationMin ?? t.arrMin - t.depMin;
          return { train_id: t.id, slot_prefix: k, name: t.name, dep: fmtTime(t.depMin), arr: fmtTime(t.arrMin) };
        });
        return record('search_trains', input, ref, facts, { trains: list });
      },
    },
    {
      name: 'quote_fares',
      description: 'All fare products for one train and seat class for this party (standard, smartEX, EX early-booking discounts, Platt Kodama...). Use it for "is Green worth it" by quoting reserved and green.',
      inputSchema: { type: 'object', properties: { train_id: { type: 'string' }, seat_class: { enum: ['nonreserved', 'reserved', 'green'] } } },
      execute(input = {}) {
        const train = findTrain(input.train_id);
        if (!train) throw new Error('unknown train_id');
        const seatClass = ['nonreserved', 'reserved', 'green'].includes(input.seat_class) ? input.seat_class : request.seatClass || 'reserved';
        const quotes = (engine.bestQuotes({ fromId: request.fromId, toId: request.toId, train, seatClass, passengers: request.passengers, date: request.date, bookingDate: request.bookingDate }) || []);
        const ref = reg.next();
        const facts = { [`${ref}_seat_class`]: seatClass, [`${ref}_train_name`]: train.name };
        const list = quotes.slice(0, 6).map((q) => {
          const k = `${ref}_${String(q.product).replace(/-/g, '_')}`;
          facts[`${k}_name`] = q.productName;
          facts[`${k}_price_total`] = q.total;
          if (q.perAdult != null) facts[`${k}_price_adult`] = q.perAdult;
          return { product: q.product, slot_prefix: k, name: q.productName, total: q.total, eligible: q.eligible, reason: q.reason || null };
        });
        const best = quotes.find((q) => q.eligible);
        if (best) { facts[`${ref}_best_price_total`] = best.total; facts[`${ref}_best_name`] = best.productName; }
        const dur = train.durationMin ?? train.arrMin - train.depMin;
        if (dur) facts[`${ref}_ride_min`] = dur;
        return record('quote_fares', input, ref, facts, { seat_class: seatClass, quotes: list });
      },
    },
    {
      name: 'recommend_seats',
      description: 'Best free seats on a train for given preferences (fuji, window, aisle, quiet, oversized). Also tells when Mt Fuji is visible.',
      inputSchema: { type: 'object', properties: { train_id: { type: 'string' }, fuji: { type: 'boolean' }, window: { type: 'boolean' }, aisle: { type: 'boolean' }, quiet: { type: 'boolean' }, oversized: { type: 'boolean' }, seat_class: { enum: ['reserved', 'green'] } } },
      execute(input = {}) {
        const train = findTrain(input.train_id);
        if (!train) throw new Error('unknown train_id');
        const cars = engine.seatMap(train, request.date, {});
        const prefs = { ...(request.prefs || {}) };
        for (const k of ['fuji', 'window', 'aisle', 'quiet', 'oversized']) if (typeof input[k] === 'boolean') prefs[k] = input[k];
        prefs.cls = input.seat_class || request.seatClass || 'reserved';
        const recs = engine.recommendSeats(cars, prefs, { fromId: request.fromId, toId: request.toId, together: (request.passengers?.adults || 1) + (request.passengers?.children || 0) }) || [];
        const ref = reg.next();
        const facts = { [`${ref}_train_name`]: train.name };
        const list = recs.slice(0, 3).map((r, i) => {
          facts[`${ref}_${i + 1}_seat_ids`] = r.seatIds.join(', ');
          return { slot_prefix: `${ref}_${i + 1}`, seat_ids: r.seatIds, reasons: r.reasons };
        });
        const side = engine.fujiSide?.(request.fromId, request.toId) || null;
        if (side) facts[`${ref}_fuji_side`] = side;
        const ft = fujiTime(train, engine);
        if (ft != null) facts[`${ref}_fuji_time`] = fmtTime(ft);
        return record('recommend_seats', input, ref, facts, { fuji_side: side, fuji_time: ft != null ? fmtTime(ft) : null, recommendations: list });
      },
    },
    {
      name: 'delay_risk',
      description: 'Delay risk for a train: probability of >=10 and >=30 min delay, expected delay, factors. If the trip has an arrive-by time, also the chance of missing it.',
      inputSchema: { type: 'object', properties: { train_id: { type: 'string' }, weather: { enum: ['clear', 'rain', 'heavy-rain', 'snow', 'typhoon'] } } },
      execute(input = {}) {
        const train = findTrain(input.train_id);
        if (!train) throw new Error('unknown train_id');
        const risk = engine.delayRisk(train, request.date, { weather: input.weather });
        const ref = reg.next();
        const facts = {
          [`${ref}_train_name`]: train.name,
          [`${ref}_p_late_10`]: pct(risk.p10),
          [`${ref}_p_late_30`]: pct(risk.p30),
          [`${ref}_late_threshold_min`]: 10,
          [`${ref}_big_delay_min`]: 30,
          [`${ref}_expected_delay_min`]: Math.round(risk.expectedMin),
        };
        let miss = null;
        if (request.arriveByMin != null && engine.missProbability) {
          miss = engine.missProbability(train.arrMin, request.arriveByMin, risk);
          facts[`${ref}_p_miss_deadline`] = pct(miss);
          facts[`${ref}_margin_min`] = request.arriveByMin - train.arrMin;
        }
        return record('delay_risk', input, ref, facts, { p10: risk.p10, p30: risk.p30, expected_min: risk.expectedMin, p_miss_deadline: miss, factors: (risk.factors || []).map((f) => f.code) });
      },
    },
    {
      name: 'wake_plan',
      description: 'Alarm and leave-home times for a train, from the user\'s home and prep time.',
      inputSchema: { type: 'object', properties: { train_id: { type: 'string' } } },
      execute(input = {}) {
        const train = findTrain(input.train_id);
        if (!train) throw new Error('unknown train_id');
        const home = request.homePlaceId ? (engine.PLACES || []).find((p) => p.id === request.homePlaceId) || null : null;
        const w = engine.wakePlan({ train, home });
        const ref = reg.next();
        const facts = {
          [`${ref}_train_name`]: train.name,
          [`${ref}_wake_time`]: fmtTime(w.wakeMin),
          [`${ref}_leave_time`]: fmtTime(w.leaveMin),
          [`${ref}_platform_by_time`]: fmtTime(w.platformByMin),
        };
        if (selected?.wake?.wakeMin != null) facts[`${ref}_sleep_delta_min`] = w.wakeMin - selected.wake.wakeMin;
        return record('wake_plan', input, ref, facts, { wake: fmtTime(w.wakeMin), leave: fmtTime(w.leaveMin) });
      },
    },
    {
      name: 'plan_trip',
      description: 'Re-plan the whole trip with a change (what-if): later/earlier departure, other date, seat class, priorities, budget. Returns the top options and differences vs the selected plan, and a patch_ref the user can apply with one tap.',
      inputSchema: { type: 'object', properties: { patch: PATCH_INPUT_SCHEMA } },
      execute(input = {}) {
        const patch = normalizePatch(input.patch || input, request, selected);
        const req2 = applyRequestPatch(request, patch);
        const res = engine.plan(req2);
        const ref = reg.next();
        const facts = {};
        const top = (res.options || []).slice(0, 3);
        const list = top.map((o, i) => {
          const k = `${ref}_${i + 1}`;
          const of = optionFacts(o, engine);
          for (const key of ['train_name', 'dep_time', 'arr_time', 'price_total', 'wake_time', 'product_name', 'arrive_dest_time', 'p_late_10']) if (of[key] != null) facts[`${k}_${key}`] = of[key];
          return { slot_prefix: k, option_id: o.id, labels: o.labels, train: o.train?.name, dep: of.dep_time, arr: of.arr_time, price: of.price_total, wake: of.wake_time };
        });
        const best = top[0];
        if (best && selected) {
          if (best.quote?.total != null && selected.quote?.total != null) facts[`${ref}_delta_price_yen`] = best.quote.total - selected.quote.total;
          if (best.wake?.wakeMin != null && selected.wake?.wakeMin != null) facts[`${ref}_delta_sleep_min`] = best.wake.wakeMin - selected.wake.wakeMin;
          const a1 = best.arriveAtDestMin ?? best.train?.arrMin;
          const a0 = selected.arriveAtDestMin ?? selected.train?.arrMin;
          if (a1 != null && a0 != null) facts[`${ref}_delta_arrive_min`] = a1 - a0;
        }
        if (patch.departAfterMin != null) facts[`${ref}_depart_after_time`] = fmtTime(patch.departAfterMin);
        reg.patches[ref] = { patch, result: res, best };
        return record('plan_trip', input, ref, facts, { patch_ref: ref, options: list, rejected_count: (res.rejected || []).length });
      },
    },
  ];
  // Wrap: tool errors become small error objects for the model (never crash the loop).
  return tools.map((t) => ({
    ...t,
    execute: async (input) => {
      try { return t.execute(input || {}); } catch (e) { return { error: String(e?.message || e) }; }
    },
    _raw: t.execute,
  }));
}

function selectedOption(planResult, selectedId) {
  const opts = planResult?.options || [];
  return opts.find((o) => o.id === selectedId) || opts[0] || null;
}

function hhmm(s) {
  if (typeof s !== 'string') return null;
  const m = s.match(/^(\d{1,2}):(\d{2})$/);
  return m ? +m[1] * 60 + +m[2] : null;
}
function validDate(s) { return typeof s === 'string' && /^\d{4}-\d{2}-\d{2}$/.test(s) ? s : null; }
function pct(x) { return x == null ? null : Math.round(x * 100); }

/** Time the train passes the Fuji viewpoint (between Mishima and Shin-Fuji), interpolated by km. */
export function fujiTime(train, engine = defaultEngine) {
  if (!train?.stops?.length || !engine.stationById) return null;
  const mid = ((safeStation(engine, 'mishima')?.km ?? 120.7) + (safeStation(engine, 'shin-fuji')?.km ?? 146.2)) / 2;
  const pts = train.stops
    .map((s) => ({ km: safeStation(engine, s.stationId)?.km, t: s.depMin ?? s.arrMin }))
    .filter((p) => p.km != null && p.t != null);
  for (let i = 0; i + 1 < pts.length; i++) {
    const a = pts[i];
    const b = pts[i + 1];
    if ((mid - a.km) * (mid - b.km) <= 0 && a.km !== b.km) return Math.round(a.t + ((mid - a.km) / (b.km - a.km)) * (b.t - a.t));
  }
  return null;
}

const PATCH_FIELDS = ['date', 'departAfterMin', 'departBeforeMin', 'arriveByMin', 'seatClass', 'passengers', 'budgetYen', 'prefs', 'priorities'];

/** Friendly patch (model/tool input) -> TripRequest patch. Arithmetic happens here, in code. */
export function normalizePatch(p, request, selected) {
  const out = {};
  if (!p || typeof p !== 'object') return out;
  if (validDate(p.date)) out.date = p.date;
  if (Number.isInteger(p.depart_after_shift_min) && Math.abs(p.depart_after_shift_min) <= 600) {
    const base = selected?.train?.depMin ?? request.departAfterMin ?? 360;
    out.departAfterMin = Math.max(0, base + p.depart_after_shift_min);
    if (p.depart_after_shift_min > 0) out.departAfterMin = base + p.depart_after_shift_min;
  } else if (hhmm(p.depart_after) != null) out.departAfterMin = hhmm(p.depart_after);
  if (hhmm(p.arrive_by) != null) out.arriveByMin = hhmm(p.arrive_by);
  if (p.arrive_by === null || p.clear_arrive_by === true) out.arriveByMin = null;
  if (['nonreserved', 'reserved', 'green'].includes(p.seat_class)) out.seatClass = p.seat_class;
  if (Number.isInteger(p.adults) || Number.isInteger(p.children)) {
    out.passengers = { adults: clampInt(p.adults ?? request.passengers?.adults ?? 1, 0, 9), children: clampInt(p.children ?? request.passengers?.children ?? 0, 0, 9) };
  }
  if (Number.isInteger(p.budget_yen) && p.budget_yen > 0) out.budgetYen = p.budget_yen;
  if (p.prefs && typeof p.prefs === 'object') {
    out.prefs = {};
    for (const k of ['fuji', 'window', 'aisle', 'quiet', 'oversized', 'together']) if (typeof p.prefs[k] === 'boolean') out.prefs[k] = p.prefs[k];
  }
  if (p.priorities && typeof p.priorities === 'object') {
    out.priorities = {};
    for (const k of ['price', 'sleep', 'speed', 'comfort', 'reliability']) if (typeof p.priorities[k] === 'number') out.priorities[k] = Math.max(0, Math.min(1, p.priorities[k]));
  }
  // Already a TripRequest-shaped patch (from our own fallback)
  for (const k of PATCH_FIELDS) if (p[k] !== undefined && out[k] === undefined && /Min$|^seatClass$|^budgetYen$/.test(k)) out[k] = p[k];
  return out;
}
function clampInt(v, lo, hi) { return Math.max(lo, Math.min(hi, Math.round(v))); }

/** Applies a TripRequest patch (prefs/priorities merged, null clears). Pure. */
export function applyRequestPatch(request, patch) {
  const r = { ...request, prefs: { ...(request.prefs || {}) }, priorities: { ...(request.priorities || {}) } };
  for (const [k, v] of Object.entries(patch || {})) {
    if (k === 'prefs' || k === 'priorities') Object.assign(r[k], v);
    else if (v === null) delete r[k];
    else r[k] = v;
  }
  if (patch?.departAfterMin != null && r.departBeforeMin != null && r.departBeforeMin <= patch.departAfterMin) delete r.departBeforeMin;
  return r;
}

// ---------------------------------------------------------------------------------------------
// askConcierge

/**
 * @param {string} question
 * @param {{ request, options }} planResult
 * @param {*} sampler
 * @param {{ engine?: object, selectedId?: string, lang?: 'en'|'ja', timeoutMs?: number }} [opts]
 * @returns {Promise<{ answer: string, proposedRequestPatch?: object, patchLabel?: string, preview?: object, source: 'llm'|'rules', toolTrace: object[], diagnostics: string[] }>}
 */
export async function askConcierge(question, planResult, sampler, opts = {}) {
  const engine = opts.engine || defaultEngine;
  const lang = opts.lang || (isJa(question) ? 'ja' : 'en');
  const request = planResult?.request;
  const selected = selectedOption(planResult, opts.selectedId);
  if (!request || !selected) return { answer: lang === 'ja' ? 'まず旅程を検索してください。' : 'Search for a trip first.', source: 'rules', toolTrace: [], diagnostics: ['no-plan'] };

  const baseFacts = baseConciergeFacts(planResult, selected, engine);
  const diagnostics = [];
  if (sampler) {
    const registry = createRegistry();
    const tools = conciergeTools(engine, request, { planResult, selectedId: selected.id, registry });
    try {
      const raw = await withTimeout(
        callJson(sampler, conciergePrompt(question, planResult, selected, baseFacts, lang), { tools: tools.map(publicTool), modelTier: 'default' }),
        opts.timeoutMs ?? 15000,
      );
      const res = acceptAnswer(raw, { ...baseFacts, ...registry.facts }, registry, request, lang);
      if (res.ok) return { ...res.value, source: 'llm', toolTrace: registry.trace, diagnostics, promptVersion: CONCIERGE_PROMPT_VERSION };
      diagnostics.push(...res.violations);
    } catch (e) {
      diagnostics.push(`llm-error:${e?.code || e?.message || e}`);
    }
  }
  const fb = answerByRules(question, planResult, selected, engine, lang);
  return { ...fb, source: 'rules', diagnostics };
}

function publicTool(t) {
  return { name: t.name, description: t.description, inputSchema: t.inputSchema, execute: t.execute };
}

function baseConciergeFacts(planResult, selected, engine) {
  const f = {};
  const sel = optionFacts(selected, engine);
  for (const [k, v] of Object.entries(sel)) f[`sel_${k}`] = v;
  (planResult.options || []).forEach((o, i) => {
    if (o === selected) return;
    const of = optionFacts(o, engine);
    for (const k of ['train_name', 'dep_time', 'arr_time', 'price_total', 'wake_time', 'product_name']) if (of[k] != null) f[`o${i + 1}_${k}`] = of[k];
  });
  const req = planResult.request;
  f.from_name = STATION_NAME(engine, req.fromId);
  f.to_name = STATION_NAME(engine, req.toId);
  f.adults = req.passengers?.adults ?? 1;
  f.children = req.passengers?.children ?? 0;
  if (req.arriveByMin != null) f.arrive_by_time = fmtTime(req.arriveByMin);
  return f;
}

function acceptAnswer(raw, facts, registry, request, lang) {
  if (!raw || typeof raw !== 'object' || typeof raw.answer !== 'string') return { ok: false, violations: ['answer: not an object with answer'] };
  const allowedStations = [request.fromId, request.toId, 'mishima', 'shin-fuji'];
  const a = renderGrounded(raw.answer, facts, { lang, allowedStations, maxLength: 320 });
  if (!a.ok) return { ok: false, violations: a.violations.map((v) => `answer: ${v}`) };
  const value = { answer: a.text };
  if (raw.patch_ref != null) {
    const p = registry.patches[raw.patch_ref];
    if (!p) return { ok: false, violations: [`patch_ref: ${raw.patch_ref} was never evaluated`] };
    value.proposedRequestPatch = p.patch;
    value.preview = previewOf(p.best);
    const label = typeof raw.patch_label === 'string' ? renderGrounded(raw.patch_label, facts, { lang, allowedStations, maxLength: 80 }) : null;
    value.patchLabel = label?.ok ? label.text : defaultPatchLabel(p, lang);
  }
  if (['yes', 'no', 'depends'].includes(raw.verdict)) value.verdict = raw.verdict;
  return { ok: true, value };
}

function previewOf(option) {
  if (!option) return null;
  const f = optionFacts(option);
  return { optionId: option.id, train: f.train_name, dep: f.dep_time, arr: f.arr_time, price: f.price_total, wake: f.wake_time };
}

function defaultPatchLabel(p, lang) {
  const f = p.best ? optionFacts(p.best) : {};
  if (!f.train_name) return lang === 'ja' ? 'この変更を適用' : 'Apply this change';
  return lang === 'ja' ? `${f.train_name}（${f.dep_time}発）に変更` : `Switch to ${f.train_name} at ${f.dep_time}`;
}

function conciergePrompt(question, planResult, selected, baseFacts, lang) {
  const req = planResult.request;
  return [
    `You are the trip concierge inside a Shinkansen booking app (Tokaido/Sanyo). promptVersion=${CONCIERGE_PROMPT_VERSION}.`,
    `The traveller is looking at a plan and asks a short question. Answer it in ${lang === 'ja' ? 'Japanese' : 'English'}, in at most two sentences, like a sharp friend who knows JR rules.`,
    'Use the tools to get any number you need (fares, times, delay risk, seats, what-if re-plans). Do not guess.',
    'NUMBERS RULE: never write digits, number words, times, prices or percentages yourself. Insert them only as {fact_key} slots,',
    'using keys from "facts" below or from the "facts" object of tool results (e.g. {r2_delta_sleep_min}). Code fills and verifies every slot; a raw number rejects your answer.',
    'For a what-if (later/earlier/other date/class/cheaper), call plan_trip and, if the change is worth it, offer it: set patch_ref to that plan_trip result\'s patch_ref and patch_label to a short button text (slots allowed).',
    'For "is Green worth it", quote_fares for reserved and green on the selected train and weigh the difference against ride length; give a verdict (yes/no/depends).',
    'No promises or guarantees about delays.',
    'Output JSON only: {"answer": string, "patch_ref": string|null, "patch_label": string|null, "verdict": "yes"|"no"|"depends"|null}.',
    'Example: {"answer":"Leaving after {r1_depart_after_time} puts you on {r1_1_train_name} at {r1_1_dep_time}: you sleep {r1_delta_sleep_min} longer for {r1_1_price_total}.","patch_ref":"r1","patch_label":"Take {r1_1_train_name}","verdict":null}',
    '',
    `trip: ${JSON.stringify({ from: baseFacts.from_name, to: baseFacts.to_name, date: req.date, passengers: req.passengers, seat_class: req.seatClass, arrive_by: baseFacts.arrive_by_time || null, selected_train_id: selected.train?.id, selected_option_id: selected.id })}`,
    `facts: ${JSON.stringify(baseFacts)}`,
    '',
    `question: ${String(question).slice(0, 300)}`,
  ].join('\n');
}

// ---------------------------------------------------------------------------------------------
// Deterministic fallback: keyword routing to the same tools

/** Classifies a follow-up question. Exported for tests and UI suggestion chips. */
export function routeQuestion(q) {
  const s = String(q || '').normalize('NFKC').toLowerCase();
  const minutes = (() => {
    let m;
    if ((m = s.match(/(\d+)\s*(min|minutes|分)/))) return +m[1];
    if ((m = s.match(/(\d+)\s*(hours?|h\b|時間)/))) return +m[1] * 60;
    if (/half an hour|30分|半時間/.test(s)) return 30;
    if (/an hour|one hour|1時間/.test(s)) return 60;
    return null;
  })();
  if (/green|グリーン|upgrade|first class|worth.*(class|seat|pay)/.test(s)) return { kind: 'green' };
  if (/later|after|sleep in|遅く|遅らせ|後に|あとに|後の/.test(s) && !/delay|late\b|遅れ|遅延/.test(s)) return { kind: 'shift', minutes: minutes ?? 30 };
  if (/earlier|before|早く|前の|早め/.test(s) && !/arrive|着/.test(s)) return { kind: 'shift', minutes: -(minutes ?? 30) };
  if (/cheap|save|less money|price|cost|安|節約|お得|割引|discount/.test(s)) return { kind: 'cheaper' };
  if (/fuji|富士/.test(s)) return { kind: 'fuji' };
  if (/late|delay|risk|on time|make it|miss|遅れ|遅延|間に合/.test(s)) return { kind: 'risk' };
  if (/fast|quick|速|早く着/.test(s)) return { kind: 'faster' };
  if (/wake|alarm|sleep|起き|アラーム|眠/.test(s)) return { kind: 'wake' };
  if (/luggage|suitcase|bag|荷物|スーツケース/.test(s)) return { kind: 'luggage' };
  if (/seat|window|aisle|席|窓|通路/.test(s)) return { kind: 'seats' };
  return { kind: 'unknown' };
}

const T = {
  en: {
    shiftBetter: 'Leaving after {r_depart_after_time}: {r_1_train_name} at {r_1_dep_time}, arriving {r_1_arr_time}. Alarm {r_1_wake_time} ({delta_sleep}), fare {r_1_price_total} ({delta_price}).',
    shiftNone: 'No train fits that change for this trip.',
    shiftEarliest: '{sel_train_name} at {sel_dep_time} is already the earliest train that fits this trip.',
    shiftLatest: '{sel_train_name} at {sel_dep_time} is already the latest train that fits this trip.',
    greenYes: 'Green on {r_train_name} costs {r_green} vs {r_reserved} ({r_diff} more, about {r_per_hour} per hour of ride). For a ride of {r_ride_min} it is worth it if you want to sleep or work: wider 2+2 seats and a calmer car.',
    greenNo: 'Green on {r_train_name} costs {r_green} vs {r_reserved} ({r_diff} more). For a ride of {r_ride_min} that is a lot; a window seat in a reserved car gets you most of the rest.',
    cheaper: 'Cheapest found: {r_1_train_name} at {r_1_dep_time} with {r_1_product_name} for {r_1_price_total} ({delta_price} vs your plan).',
    cheaperSame: 'Your plan is already the cheapest fit: {sel_product_name} at {sel_price_total}.',
    fuji: 'Mt Fuji is on the {r_fuji_side} side; {r_train_name} passes it around {r_fuji_time}. Best free seats: {r_1_seat_ids}.',
    fujiNoTime: 'Mt Fuji is on the {r_fuji_side} side, between Mishima and Shin-Fuji. Best free seats: {r_1_seat_ids}.',
    noFuji: 'This route does not pass Mt Fuji (it is seen between Mishima and Shin-Fuji).',
    risk: '{r_train_name}: {r_p_late_10} chance of a delay of {r_late_threshold_min} or more, {r_p_late_30} for {r_big_delay_min} or more.',
    riskDeadline: '{r_train_name}: {r_p_late_10} chance of a delay of {r_late_threshold_min} or more; chance of missing your {arrive_by_time} target: {r_p_miss_deadline}.',
    wake: 'For {r_train_name}, the alarm is {r_wake_time} and you leave home at {r_leave_time}.',
    luggage: 'Bags over 160 cm (sum of sides) need an oversized-baggage seat reserved in advance, the last row of the car. Up to 250 cm is allowed; turning up without the reservation costs a fee.',
    seats: 'Best free seats on {r_train_name}: {r_1_seat_ids}.',
    unknown: 'Your plan: {sel_train_name} at {sel_dep_time}, {sel_price_total}, alarm {sel_wake_time}. Try asking "is Green worth it?", "what if I leave later?" or "can I see Fuji?".',
    more: '{n} more', less: '{n} less', same: 'same',
  },
  ja: {
    shiftBetter: '{r_depart_after_time}以降なら{r_1_train_name}（{r_1_dep_time}発、{r_1_arr_time}着）。起床{r_1_wake_time}（{delta_sleep}）、運賃{r_1_price_total}（{delta_price}）。',
    shiftNone: 'その条件に合う列車はありません。',
    shiftEarliest: '{sel_train_name}（{sel_dep_time}発）がこの旅程で最も早い列車です。',
    shiftLatest: '{sel_train_name}（{sel_dep_time}発）がこの旅程で最も遅い列車です。',
    greenYes: '{r_train_name}のグリーン車は{r_green}、普通車指定席は{r_reserved}（差額{r_diff}、乗車一時間あたり約{r_per_hour}）。{r_ride_min}の乗車なら、眠りたい・仕事したいなら価値ありです。',
    greenNo: '{r_train_name}のグリーン車は{r_green}、指定席は{r_reserved}（差額{r_diff}）。{r_ride_min}の乗車なら、指定席の窓側で十分でしょう。',
    cheaper: '最安：{r_1_train_name}（{r_1_dep_time}発）、{r_1_product_name}で{r_1_price_total}（現在のプランと比べ{delta_price}）。',
    cheaperSame: '現在のプランが最安です：{sel_product_name}で{sel_price_total}。',
    fuji: '富士山は{r_fuji_side}席側。{r_train_name}は{r_fuji_time}頃に通過します。おすすめの空席：{r_1_seat_ids}。',
    fujiNoTime: '富士山は{r_fuji_side}席側（三島〜新富士の間）。おすすめの空席：{r_1_seat_ids}。',
    noFuji: 'このルートは富士山の見える区間（三島〜新富士）を通りません。',
    risk: '{r_train_name}：{r_late_threshold_min}以上遅れる確率{r_p_late_10}、{r_big_delay_min}以上は{r_p_late_30}。',
    riskDeadline: '{r_train_name}：{r_late_threshold_min}以上遅れる確率{r_p_late_10}、{arrive_by_time}に間に合わない確率{r_p_miss_deadline}。',
    wake: '{r_train_name}なら起床{r_wake_time}、家を出るのは{r_leave_time}。',
    luggage: '三辺の合計が160cmを超える荷物は「特大荷物スペースつき座席」の事前予約が必要です（最後列）。250cmまで持ち込めます。',
    seats: '{r_train_name}のおすすめ空席：{r_1_seat_ids}。',
    unknown: '現在のプラン：{sel_train_name} {sel_dep_time}発、{sel_price_total}、起床{sel_wake_time}。「グリーン車の価値は？」「もっと遅く出たら？」「富士山は見える？」と聞いてみてください。',
    more: '{n}増', less: '{n}減', same: '変わらず',
  },
};

function answerByRules(question, planResult, selected, engine, lang) {
  const route = routeQuestion(question);
  const request = planResult.request;
  const registry = createRegistry();
  const tools = Object.fromEntries(conciergeTools(engine, request, { planResult, selectedId: selected.id, registry }).map((t) => [t.name, t._raw]));
  const L = T[lang] || T.en;
  const base = baseConciergeFacts(planResult, selected, engine);
  const say = (tpl, facts) => {
    const all = { ...base, ...facts };
    try { return fillSlots(tpl, all, { lang }); } catch { return fillSlots(L.unknown, base, { lang }); }
  };
  // re-key a tool result's facts from "r3_..." to "r_..."
  const rk = (res) => Object.fromEntries(Object.entries(res.facts).map(([k, v]) => [k.replace(/^r\d+_/, 'r_'), v]));
  const delta = (n, unitKey) => {
    if (n == null) return '';
    if (n === 0) return L.same;
    return (n > 0 ? L.more : L.less).replace('{n}', formatFact(unitKey, Math.abs(n), lang));
  };
  const trace = () => registry.trace;

  try {
    switch (route.kind) {
      case 'shift':
      case 'cheaper':
      case 'faster': {
        const patch = route.kind === 'shift' ? { depart_after_shift_min: route.minutes }
          : route.kind === 'cheaper' ? { priorities: { price: 1, speed: 0.2, comfort: 0.1 } }
          : { priorities: { speed: 1 } };
        const res = tools.plan_trip({ patch });
        const p = registry.patches[res.ref];
        if (!p.best) return { answer: L.shiftNone, toolTrace: trace() };
        let best = p.best;
        if (route.kind === 'shift' && best.train?.id === selected.train?.id) return { answer: say(route.minutes > 0 ? L.shiftLatest : L.shiftEarliest, {}), toolTrace: trace() };
        if (route.kind === 'cheaper') {
          // the cheapest option, not the top-ranked one
          best = [...(p.result.options || [])].sort((a, b) => (a.quote?.total ?? 1e9) - (b.quote?.total ?? 1e9))[0];
          if (best.quote?.total >= selected.quote?.total) return { answer: say(L.cheaperSame, {}), toolTrace: trace() };
          p.best = best;
        }
        let patchExtra = {};
        if (route.kind === 'shift' && route.minutes > 0) {
          // "Leave later" means the next sensible train after the shift, not the last one of the day:
          // earliest departure at/after the new time, preferring the same train type.
          const after = p.patch.departAfterMin ?? 0;
          const later = [...(p.result.options || [])].filter((o) => o.train?.depMin >= after).sort((a, b) => a.train.depMin - b.train.depMin);
          const pick = later.find((o) => o.train.type === selected.train?.type) || later[0];
          if (pick) { best = pick; p.best = pick; patchExtra = { departBeforeMin: pick.train.depMin + 60 }; }
        }
        const f = rk(res);
        const bf = optionFacts(best, engine);
        for (const k of ['train_name', 'dep_time', 'arr_time', 'price_total', 'wake_time', 'product_name']) if (bf[k] != null) f[`r_1_${k}`] = bf[k];
        const dSleep = best.wake?.wakeMin != null && selected.wake?.wakeMin != null ? best.wake.wakeMin - selected.wake.wakeMin : null;
        const dPrice = best.quote?.total != null && selected.quote?.total != null ? best.quote.total - selected.quote.total : null;
        f.delta_sleep = '';
        if (lang === 'en' && dSleep != null) f.delta_sleep = dSleep === 0 ? 'same alarm' : dSleep > 0 ? `${formatFact('x_min', dSleep)} more sleep` : `${formatFact('x_min', -dSleep)} earlier`;
        if (lang === 'ja' && dSleep != null) f.delta_sleep = dSleep === 0 ? '同じ' : dSleep > 0 ? `${formatFact('x_min', dSleep, 'ja')}長く眠れる` : `${formatFact('x_min', -dSleep, 'ja')}早起き`;
        f.delta_price = delta(dPrice, 'x_yen');
        if (route.kind === 'shift' && !f.r_depart_after_time) f.r_depart_after_time = fmtTime(p.patch.departAfterMin);
        const tpl = route.kind === 'cheaper' ? L.cheaper : L.shiftBetter;
        const patch2 = route.kind === 'cheaper' ? { ...p.patch, departAfterMin: best.train?.depMin } : { ...p.patch, ...patchExtra };
        return {
          answer: say(tpl, f),
          proposedRequestPatch: patch2,
          patchLabel: defaultPatchLabel({ best }, lang),
          preview: previewOf(best),
          toolTrace: trace(),
        };
      }
      case 'green': {
        const r = tools.quote_fares({ seat_class: 'reserved' });
        const g = tools.quote_fares({ seat_class: 'green' });
        // Compare like with like: the product the plan actually uses, in both classes.
        const same = (list) => list.find((q) => q.eligible && q.product === selected.quote?.product);
        const rq = same(r.quotes) || (selected.quote ? { total: selected.quote.total } : null) || r.quotes.find((q) => q.eligible);
        const gq = same(g.quotes) || g.quotes.find((q) => q.eligible) || g.quotes[0];
        if (!rq || !gq) return { answer: say(L.unknown, {}), toolTrace: trace() };
        const ride = selected.train?.durationMin ?? (selected.train.arrMin - selected.train.depMin);
        const diff = gq.total - rq.total;
        const pax = (request.passengers?.adults || 1) + (request.passengers?.children || 0);
        const perHour = Math.round(diff / pax / Math.max(ride / 60, 0.5) / 10) * 10;
        const f = { r_train_name: selected.train.name, r_green: gq.total, r_reserved: rq.total, r_diff: diff, r_per_hour: perHour, r_ride_min: ride };
        // keys need yen formatting: rename to yen-ish keys
        const yen = { r_train_name: f.r_train_name, r_green: formatFact('price', gq.total, lang), r_reserved: formatFact('price', rq.total, lang), r_diff: formatFact('price', diff, lang), r_per_hour: formatFact('price', perHour, lang), r_ride_min: formatFact('ride_min', ride, lang) };
        const comfortWeight = request.priorities?.comfort ?? 0.3;
        const priceWeight = request.priorities?.price ?? 0.5;
        const worth = ride >= 90 && perHour <= 2500 && priceWeight < 0.9 || comfortWeight >= 0.8;
        const greenPatch = { seatClass: 'green' };
        return {
          answer: say(worth ? L.greenYes : L.greenNo, yen),
          verdict: worth ? 'yes' : priceWeight >= 0.9 ? 'no' : 'depends',
          ...(worth ? { proposedRequestPatch: greenPatch, patchLabel: lang === 'ja' ? `グリーン車にする（+${formatFact('price', diff, 'ja')}）` : `Upgrade to Green (+${formatFact('price', diff)})` } : {}),
          toolTrace: trace(),
        };
      }
      case 'fuji': {
        const side = engine.fujiSide?.(request.fromId, request.toId);
        if (!side) return { answer: L.noFuji, toolTrace: trace() };
        const res = tools.recommend_seats({ fuji: true, window: true });
        const f = rk(res);
        if (!f.r_1_seat_ids) f.r_1_seat_ids = lang === 'ja' ? '空席なし' : 'none free';
        return {
          answer: say(f.r_fuji_time ? L.fuji : L.fujiNoTime, f),
          proposedRequestPatch: request.prefs?.fuji ? undefined : { prefs: { fuji: true, window: true } },
          patchLabel: request.prefs?.fuji ? undefined : (lang === 'ja' ? '富士山側の席にする' : 'Get a Fuji-side seat'),
          toolTrace: trace(),
        };
      }
      case 'risk': {
        const res = tools.delay_risk({});
        const f = rk(res);
        return { answer: say(f.r_p_miss_deadline != null ? L.riskDeadline : L.risk, f), toolTrace: trace() };
      }
      case 'wake': {
        const res = tools.wake_plan({});
        return { answer: say(L.wake, rk(res)), toolTrace: trace() };
      }
      case 'luggage':
        return {
          answer: L.luggage,
          proposedRequestPatch: request.prefs?.oversized ? undefined : { prefs: { oversized: true } },
          patchLabel: request.prefs?.oversized ? undefined : (lang === 'ja' ? '特大荷物スペースつき座席にする' : 'Reserve an oversized-baggage seat'),
          toolTrace: trace(),
        };
      case 'seats': {
        const res = tools.recommend_seats({});
        return { answer: say(L.seats, rk(res)), toolTrace: trace() };
      }
      default:
        return { answer: say(L.unknown, {}), toolTrace: trace() };
    }
  } catch (e) {
    return { answer: say(L.unknown, {}), toolTrace: trace(), diagnostics: [`rules-error:${e.message}`] };
  }
}

async function callJson(sampler, prompt, opts) {
  if (typeof sampler.json === 'function') {
    try {
      return await sampler.json(prompt, opts);
    } catch (e) {
      // Permission/rate errors are final; anything else (e.g. JSON mode not available with tools)
      // gets one retry in text mode with tolerant JSON extraction.
      if (typeof sampler !== 'function' || ['not_granted', 'rate_limited', 'timeout'].includes(e?.code)) throw e;
    }
  }
  const r = await sampler(prompt, opts);
  return parseJsonLoose(r?.text);
}

// ---------------------------------------------------------------------------------------------
// Proactive suggestion chips (deterministic): the questions worth asking about THIS plan.

/**
 * Up to 4 context-aware follow-up chips for the selected option. Tapping one calls askConcierge
 * with `question`. Pure code, no model: chips only appear when the engine data says the answer is
 * interesting (e.g. "leave later" only if a later train exists that is not more expensive).
 * @returns {{ id: string, question: string, kind: string }[]}
 */
export function suggestQuestions(planResult, opts = {}) {
  const engine = opts.engine || defaultEngine;
  const lang = opts.lang || 'en';
  const req = planResult?.request;
  const sel = selectedOption(planResult, opts.selectedId);
  if (!req || !sel?.train) return [];
  const ja = lang === 'ja';
  const out = [];
  const push = (id, kind, en, jaText) => out.push({ id, kind, question: ja ? jaText : en });
  const wake = sel.wake?.wakeMin;
  // Later train with a later alarm and no price increase?
  const later = (planResult.options || []).find((o) => o !== sel && o.train?.depMin > sel.train.depMin && (o.quote?.total ?? 1e9) <= (sel.quote?.total ?? 0) && (req.arriveByMin == null || (o.arriveAtDestMin ?? o.train.arrMin) <= req.arriveByMin));
  if (later || (wake != null && wake < 6 * 60)) push('later', 'shift', 'What if I leave 30 minutes later?', '30分遅く出たら？');
  if (req.arriveByMin != null) push('risk', 'risk', `Will I make it by ${fmtTime(req.arriveByMin)}?`, `${fmtTime(req.arriveByMin)}に間に合う？`);
  if (engine.fujiSide?.(req.fromId, req.toId) && !req.prefs?.fuji) push('fuji', 'fuji', 'Can I see Mt Fuji?', '富士山は見える？');
  const ride = sel.train.durationMin ?? sel.train.arrMin - sel.train.depMin;
  if (req.seatClass !== 'green' && ride >= 90) push('green', 'green', 'Is Green worth it?', 'グリーン車にする価値ある？');
  const cheaper = (planResult.options || []).some((o) => (o.quote?.total ?? 1e9) < (sel.quote?.total ?? 0));
  if (cheaper || (req.priorities?.price ?? 0) >= 0.8) push('cheaper', 'cheaper', 'Anything cheaper?', 'もっと安くならない？');
  if (!req.prefs?.oversized) push('luggage', 'luggage', 'I have a big suitcase', '大きな荷物があります');
  return out.slice(0, opts.max ?? 4);
}
