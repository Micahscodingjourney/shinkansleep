// Shinkansleep booking prototype: page controller.
// Engine + AI modules are plain ES modules next to this page (see ../CONTRACT.md).
// LLM proposes, code disposes: every AI result here also has a rules fallback, and the page
// renders immediately with rules and lights AI up when the `sample` capability resolves.

import { h, icon, fujiIcon, trainIcon, yen, hhmm, dur, niceDate, parseHM, jstNow, hash, sourceBadge, pct } from './ui-util.js';
import { makeFx } from './ui-train.js';
import { renderSeatMap, carOfSeat, carUsable } from './ui-seats.js';

const $ = id => document.getElementById(id);

let E = null, AI_I = null, AI_C = null, AI_D = null;

const DEFAULT_TEXT = 'Tokyo to Kyoto this Saturday morning, 2 people, Fuji side';
const EXAMPLES = [
  DEFAULT_TEXT,
  'Shibuya to Fushimi Inari tomorrow, arrive by 11',
  '明日の夕方 新大阪から東京 グリーン車',
  'Cheapest way to Hiroshima next Friday, big suitcase',
  'Nagoya day trip Sunday, as much sleep as possible',
];
const STEPS = [['where', 'Trip'], ['plans', 'Plans'], ['seats', 'Seats'], ['review', 'Review'], ['ticket', 'Ticket']];
const PRESETS = {
  balanced: { label: 'Balanced', p: { price: 0.6, sleep: 0.6, speed: 0.5, comfort: 0.4, reliability: 0.5 } },
  price: { label: 'Cheapest', p: { price: 1, sleep: 0.25, speed: 0.15, comfort: 0.1, reliability: 0.3 } },
  sleep: { label: 'Most sleep', p: { price: 0.25, sleep: 1, speed: 0.3, comfort: 0.3, reliability: 0.5 } },
  speed: { label: 'Fastest', p: { price: 0.2, sleep: 0.3, speed: 1, comfort: 0.2, reliability: 0.5 } },
  comfort: { label: 'Comfort', p: { price: 0.2, sleep: 0.5, speed: 0.4, comfort: 1, reliability: 0.6 } },
};
const LABELS = {
  cheapest: ['Cheapest', 'green'], 'most-sleep': ['Most sleep', 'blue'], fastest: ['Fastest', 'amber'],
  balanced: ['Best balance', 'night'], fuji: ['Fuji view', 'fuji'], safest: ['Safest', 'teal'],
};
const REASONS = { fuji: 'Mt Fuji side', window: 'Window', aisle: 'Aisle', together: 'Sitting together', oversized: 'Big-luggage space', quiet: 'Quiet car' };
const CLASSES = [['reserved', 'Reserved'], ['green', 'Green car'], ['gran', 'Gran Class'], ['nonreserved', 'Non-reserved']];
const PREFS = [['fuji', 'Fuji side'], ['window', 'Window'], ['aisle', 'Aisle'], ['together', 'Together'], ['quiet', 'Quiet'], ['oversized', 'Big luggage']];
const SUGGEST = ['What if I leave later?', 'Can I see Mt Fuji?', 'Is it cheaper on a Kodama?', 'Arrive before 10?'];

// ---------- state (one plain object, survives republish via claude.hot) ----------
const state = {
  v: 1,
  view: 'where',
  text: DEFAULT_TEXT,
  request: null, issues: [], confidence: {}, intentSource: null,
  prio: null,
  chosenId: null, car: null, seatIds: [],
  explain: null,
  qa: [],
  ic: true,
  booking: null,
  disruption: { delayMin: 30, cancelled: false },
  rebook: null,
};
// derived / transient, never snapshotted
const ui = { busy: {}, aiState: 'pending', trace: [], planKey: '', plan: null, planErr: null, carsKey: '', cars: null, tok: 0, lastAlarm: null };
let sampler = null, dictation = null, fx = null;

// ---------- boot ----------
window.claude?.hot?.snapshot?.(() => state);
if (window.claude?.hot?.ready) window.claude.hot.ready(start);
else start(window.claude?.hot?.data ?? {});

async function start(data) {
  if (data && typeof data === 'object' && data.v === 1) Object.assign(state, data);
  fx = makeFx($('fx'));
  wireStatic();
  tickClock(); setInterval(tickClock, 30e3);
  connectAI();
  try {
    [E, AI_I, AI_C, AI_D] = await Promise.all([
      import('../engine/index.js'), import('../ai/intent.js'), import('../ai/concierge.js'), import('../ai/disruption.js'),
    ]);
  } catch (err) {
    console.warn('booking modules failed to load', err);
    $('trip').replaceChildren(h('div', { class: 'card warnbox' }, 'The booking engine did not load, so this preview cannot plan trips right now.'));
    return;
  }
  if (!state.request) await understandText(state.text, false);
  if (!state.request) state.view = 'where';
  go(state.view, { keepScroll: true });
}

function wireStatic() {
  const input = $('whereInput');
  input.value = state.text;
  $('whereForm').addEventListener('submit', e => {
    e.preventDefault();
    const t = input.value.trim();
    if (!t) { input.focus({ preventScroll: true }); return; }
    understandText(t, true);
  });
  $('examples').replaceChildren(...EXAMPLES.map(t => h('button', {
    type: 'button', class: 'ex press', onclick: () => { input.value = t; understandText(t, true); },
  }, t)));
  $('mascot').addEventListener('click', () => fx.passBy(Math.random() < 0.5 ? 1 : -1));
  $('mic').addEventListener('click', onMic);
}

function tickClock() {
  $('clock').textContent = hhmm(jstNow().nowMin);
}

// ---------- AI capabilities ----------
function connectAI() {
  const use = window.claude?.use;
  if (!use) { setAiState('off'); }
  else {
    Promise.resolve(use('sample')).then(s => {
      sampler = s ? traced(s) : null;
      setAiState(s ? 'on' : 'off');
      if (s && state.view === 'plans') ensureExplain(true);
    }).catch(() => setAiState('off'));
    Promise.resolve(use('dictation')).then(d => {
      dictation = d || null;
      if (!d) return;
      $('mic').hidden = false;
      let base = '';
      d.onPartial?.(({ text }) => { $('whereInput').value = (base + text).trim(); showListening(text); });
      d.onFinal?.(({ text }) => { base = (base + text + ' '); $('whereInput').value = base.trim(); });
      d.onState?.(({ state: st }) => {
        const on = st === 'listening';
        $('mic').setAttribute('aria-pressed', String(on));
        $('mic').classList.toggle('on', on);
        if (on) { base = ''; showListening(''); }
        else {
          $('listening').hidden = true;
          const t = $('whereInput').value.trim();
          if (t && t !== state.text) understandText(t, true);
        }
      });
    }).catch(() => {});
  }
}

function onMic() {
  const d = dictation;
  if (!d) return;
  if ($('mic').getAttribute('aria-pressed') === 'true') { d.stop?.().catch?.(() => {}); return; }
  $('whereInput').value = '';
  d.start().catch(err => {
    if (err?.code === 'not_granted' || err?.message === 'not_granted') { $('mic').hidden = true; dictation = null; }
    toast('Voice input is not available. Type your trip instead.');
  });
}

function showListening(text) {
  const el = $('listening');
  el.hidden = false;
  el.textContent = text ? `Listening… “${text}”` : 'Listening… say where and when.';
}

function setAiState(s) {
  ui.aiState = s;
  const el = $('aiState');
  el.dataset.s = s;
  el.querySelector('span').textContent =
    s === 'on' ? 'AI on: the model drafts, the engine checks.'
      : s === 'denied' ? 'AI was not allowed in this view. Rules are doing the work.'
        : s === 'off' ? 'Rules mode: no AI model in this view, and everything still works.'
          : 'Connecting to AI… everything already works with rules.';
}

/** Wrap the platform sampler: log model calls and tool calls to the trace panel, catch "not granted". */
function traced(s) {
  const wrap = opts => {
    if (!opts?.tools) return opts;
    return {
      ...opts,
      tools: opts.tools.map(t => ({
        ...t,
        execute: async input => {
          trace('tool', `${t.name}(${short(input)})`);
          const out = await t.execute(input);
          return out;
        },
      })),
    };
  };
  const guard = p => p.catch(err => {
    if (err?.code === 'not_granted') { sampler = null; setAiState('denied'); }
    trace('error', `model call failed${err?.code ? ': ' + err.code : ''}, rules take over`);
    throw err;
  });
  const f = (input, opts) => { trace('model', 'sample' + (opts?.tools ? ` with ${opts.tools.length} tools` : '')); return guard(s(input, wrap(opts))); };
  f.json = (input, opts) => { trace('model', 'sample.json' + (opts?.tools ? ` with ${opts.tools.length} tools` : '')); return guard(s.json(input, wrap(opts))); };
  return f;
}

function short(v) {
  try { const s = JSON.stringify(v); return s.length > 80 ? s.slice(0, 77) + '…' : s; } catch { return '…'; }
}

function trace(kind, text) {
  ui.trace.unshift({ kind, text, t: hhmm(jstNow().nowMin) });
  ui.trace.length = Math.min(ui.trace.length, 60);
  $('traceCount').textContent = String(ui.trace.length);
  $('trace').replaceChildren(...ui.trace.map(e => h('li', { class: 'tr-' + e.kind }, h('b', null, e.kind), ' ', e.text)));
}

// ---------- context + planning ----------
function ctx() {
  const { today, nowMin } = jstNow();
  return { today, nowMin };
}

async function understandText(text, useAI) {
  if (!AI_I) return;
  const tok = ++ui.tok;
  state.text = text;
  ui.busy.intent = true;
  renderWhereBusy();
  let r;
  const s = useAI ? sampler : null;
  try {
    // Rules answer first (instant), the model refines it when it arrives.
    r = await AI_I.understand(text, ctx(), s, {
      onRules: rr => {
        if (!s || tok !== ui.tok || !rr?.request?.toId) return;
        applyIntent(rr, true);
      },
    });
  } catch (err) {
    console.warn('understand failed, using rules', err);
    try {
      const draft = AI_I.parseIntentFallback(text, ctx());
      r = { ...AI_I.resolveIntent(draft, ctx()), source: 'rules' };
    } catch (err2) { console.warn(err2); r = null; }
  }
  if (tok !== ui.tok) return;
  ui.busy.intent = false;
  ui.refining = false;
  if (!r?.request) {
    renderWhereBusy();
    toast('I could not read that trip. Try “Tokyo to Kyoto Saturday 8am”.');
    return;
  }
  trace(r.source === 'llm' ? 'model' : 'rules', `understood: ${stationName(r.request.fromId)} → ${stationName(r.request.toId)}, ${r.request.date}`);
  if (r.source === 'llm') (r.diagnostics || []).filter(d => !d.startsWith('latency')).forEach(d => trace('check', d));
  applyIntent(r, false);
  if (useAI) scrollInView($('trip'));
}

function applyIntent(r, refining) {
  state.request = r.request;
  state.issues = r.issues || [];
  state.confidence = r.confidence || {};
  state.intentSource = r.source || 'rules';
  ui.refining = refining;
  state.prio = null;
  resetDownstream();
  if (state.view !== 'where') go('where');
  else renderWhere();
}

function resetDownstream() {
  state.chosenId = null; state.seatIds = []; state.car = null; state.qa = []; state.explain = null;
}

function currentRequest() {
  const r = state.request;
  if (!r) return null;
  return {
    ...r,
    priorities: state.prio ? PRESETS[state.prio].p : (r.priorities || PRESETS.balanced.p),
    bookingDate: r.bookingDate || jstNow().today,
  };
}

function getPlan() {
  const req = currentRequest();
  if (!req || !E) return null;
  const key = JSON.stringify(req);
  if (key !== ui.planKey) {
    ui.planKey = key;
    try { ui.plan = E.plan(req); ui.planErr = null; }
    catch (err) { console.warn('plan failed', err); ui.plan = null; ui.planErr = err; }
  }
  return ui.plan;
}

const chosen = () => getPlan()?.options?.find(o => o.id === state.chosenId) || null;
const need = () => Math.max(1, (state.request?.passengers?.adults ?? 1) + (state.request?.passengers?.children ?? 0));

function stationName(id) {
  if (!id) return '?';
  try { return E?.stationById(id)?.en || id; } catch { return id; }
}
function stationJa(id) {
  try { return E?.stationById(id)?.ja || ''; } catch { return ''; }
}
function placeById(id) {
  return id ? (E?.PLACES || []).find(p => p.id === id) || null : null;
}

// ---------- navigation ----------
function reachable(v) {
  switch (v) {
    case 'where': return true;
    case 'plans': return !!state.request;
    case 'seats': return !!chosen();
    case 'review': return !!chosen() && state.seatIds.length === need();
    case 'ticket': return !!state.booking;
    default: return false;
  }
}

function go(v, { keepScroll = false } = {}) {
  if (!reachable(v)) v = state.booking ? 'ticket' : state.request ? (chosen() ? 'seats' : 'plans') : 'where';
  if (v === 'plans' && !state.request) v = 'where';
  const prev = state.view;
  state.view = v;
  for (const [id] of STEPS) $('v-' + id).hidden = id !== v;
  renderSteps();
  ({ where: renderWhere, plans: renderPlans, seats: renderSeats, review: renderReview, ticket: renderTicket })[v]();
  const sec = $('v-' + v);
  if (!keepScroll || prev !== v) sec.scrollTop = 0;
  if (prev !== v && !keepScroll) sec.querySelector('h1')?.focus({ preventScroll: true });
}

function renderSteps() {
  const idx = STEPS.findIndex(s => s[0] === state.view);
  $('steps').replaceChildren(...STEPS.map(([id, label], i) => h('button', {
    type: 'button',
    class: 'stp' + (i < idx ? ' done' : ''),
    'aria-current': id === state.view ? 'step' : null,
    disabled: !reachable(id),
    onclick: () => go(id),
  }, h('i', null, String(i + 1)), h('span', null, label))));
}

function topbar(title, back, right) {
  return h('header', { class: 'topbar' },
    back ? h('button', { type: 'button', class: 'icon press', 'aria-label': 'Back', onclick: () => go(back) }, '‹') : h('span', { class: 'iconpad' }),
    h('h1', { tabindex: '-1' }, title),
    right || h('span', { class: 'iconpad' }));
}

// ---------- 1. where ----------
function renderWhereBusy() {
  $('whereGo').classList.toggle('spin', !!ui.busy.intent);
  $('whereGo').setAttribute('aria-busy', String(!!ui.busy.intent));
}

function renderWhere() {
  renderWhereBusy();
  const input = $('whereInput');
  if (document.activeElement !== input) input.value = state.text;
  const r = state.request;
  const box = $('trip');
  if (!r) { box.replaceChildren(); return; }
  const activeId = document.activeElement?.id;
  const conf = f => {
    const c = state.confidence || {};
    const v = c[f] ?? c[f.replace(/Id$/, '')];
    return typeof v === 'number' ? v : 1;
  };
  const unsure = f => conf(f) < 0.6 ? ' unsure' : '';

  const stations = E.STATIONS || [];
  const stSelect = (id, key, label) => field(label, unsure(key), h('select', {
    id, onchange: e => patchRequest({ [key]: e.target.value }),
  }, stations.map(s => h('option', { value: s.id, selected: s.id === r[key] }, `${s.en} ${s.ja}`))));

  const mode = r.arriveByMin != null ? 'arrive' : r.departAfterMin != null ? 'depart' : 'any';
  const timeVal = mode === 'arrive' ? r.arriveByMin : mode === 'depart' ? r.departAfterMin : null;
  const homes = (E.PLACES || []).filter(p => p.kind === 'home');
  const pois = (E.PLACES || []).filter(p => p.kind === 'poi' && (p.stationId === r.toId || p.id === r.destPlaceId));
  const pax = r.passengers || { adults: 1, children: 0 };
  const plan = getPlan();
  const nOpt = plan?.options?.length || 0;
  const cheapest = nOpt ? Math.min(...plan.options.map(o => o.quote?.total ?? Infinity)) : null;

  const card = h('div', { class: 'card trip' },
    h('div', { class: 'cardhead' }, h('h2', null, 'Your trip'), sourceBadge(state.intentSource),
      ui.refining ? h('span', { class: 'thinking' }, 'AI is reading…') : h('span', { class: 'hint' }, 'Tap anything to change it')),
    h('div', { class: 'route' },
      stSelect('fFrom', 'fromId', 'From'),
      h('button', { type: 'button', class: 'swap press', 'aria-label': 'Swap from and to', onclick: () => patchRequest({ fromId: r.toId, toId: r.fromId, destPlaceId: null }) }, '⇅'),
      stSelect('fTo', 'toId', 'To')),
    h('div', { class: 'fields' },
      field('Date', unsure('date'), h('input', { id: 'fDate', type: 'date', value: r.date, min: jstNow().today, onchange: e => e.target.value && patchRequest({ date: e.target.value }) })),
      field('Class', unsure('seatClass'), h('select', { id: 'fCls', onchange: e => patchRequest({ seatClass: e.target.value }) },
        CLASSES.map(([v, l]) => h('option', { value: v, selected: (r.seatClass || 'reserved') === v }, l)))),
      field('When', unsure(mode === 'arrive' ? 'arriveByMin' : 'departAfterMin'), h('div', { class: 'when' },
        h('select', { id: 'fMode', 'aria-label': 'Time rule', onchange: e => setWhen(e.target.value, timeVal ?? 8 * 60) },
          h('option', { value: 'depart', selected: mode === 'depart' }, 'Leave after'),
          h('option', { value: 'arrive', selected: mode === 'arrive' }, 'Arrive by'),
          h('option', { value: 'any', selected: mode === 'any' }, 'Any time')),
        mode !== 'any' ? h('input', { id: 'fTime', type: 'time', 'aria-label': 'Time', value: hhmm(timeVal), onchange: e => { const m = parseHM(e.target.value); if (m != null) setWhen(mode, m); } }) : null,
        mode === 'depart' && r.departBeforeMin != null ? [h('span', { class: 'to' }, '–'), h('input', { id: 'fTime2', type: 'time', 'aria-label': 'Leave before', value: hhmm(r.departBeforeMin), onchange: e => { const m = parseHM(e.target.value); patchRequest({ departBeforeMin: m ?? undefined }); } })] : null)),
      field('People', unsure('passengers'), h('div', { class: 'steppers' },
        stepper('Adults', pax.adults, 1, 9, v => patchRequest({ passengers: { ...pax, adults: v } }), 'fAd'),
        stepper('Kids', pax.children || 0, 0, 9, v => patchRequest({ passengers: { ...pax, children: v } }), 'fCh'))),
      field('From home', unsure('homePlaceId'), h('select', { id: 'fHome', onchange: e => patchRequest({ homePlaceId: e.target.value || null }) },
        h('option', { value: '' }, 'Straight to the station'),
        homes.map(p => h('option', { value: p.id, selected: p.id === r.homePlaceId }, `${p.en} (${p.minutes} min to ${stationName(p.stationId)})`)))),
      field('Going to', unsure('destPlaceId'), h('select', { id: 'fDest', onchange: e => patchRequest({ destPlaceId: e.target.value || null }) },
        h('option', { value: '' }, `${stationName(r.toId)} station`),
        pois.map(p => h('option', { value: p.id, selected: p.id === r.destPlaceId }, `${p.en} (+${p.minutes} min)`))))),
    h('div', { class: 'prefs', role: 'group', 'aria-label': 'Seat wishes' },
      PREFS.map(([k, l]) => h('button', {
        type: 'button', id: 'fp-' + k, class: 'pref press', 'aria-pressed': String(!!r.prefs?.[k]),
        onclick: () => patchRequest({ prefs: { ...r.prefs, [k]: !r.prefs?.[k] } }),
      }, k === 'fuji' ? fujiIcon() : null, l))),
    state.issues?.length ? h('ul', { class: 'issues' }, state.issues.map(i => h('li', null, i.message || String(i)))) : null,
    h('div', { class: 'sticky' }, h('button', { type: 'button', class: 'cta press', id: 'toPlans', disabled: !nOpt, onclick: () => go('plans') },
      nOpt ? `See ${nOpt} plan${nOpt > 1 ? 's' : ''} · from ${yen(cheapest)}` : (ui.planErr ? 'Planner error, check the trip' : 'No trains match, try another time'))));
  box.replaceChildren(card);
  if (activeId && activeId !== 'whereInput') $(activeId)?.focus({ preventScroll: true });
}

function field(label, extra, control) {
  const wide = ['When', 'People', 'From home', 'Going to'].includes(label);
  return h('label', { class: 'fld' + (extra || '') + (wide ? ' wide' : '') }, h('span', { class: 'fl' }, label, extra ? h('em', null, ' check') : null), control);
}

function stepper(label, value, min, max, set, id) {
  return h('div', { class: 'stepper', role: 'group', 'aria-label': label },
    h('button', { type: 'button', id: id + '-', 'aria-label': `Fewer ${label.toLowerCase()}`, disabled: value <= min, onclick: e => { e.preventDefault(); set(value - 1); } }, '−'),
    h('span', null, h('b', null, String(value)), ' ', label.toLowerCase()),
    h('button', { type: 'button', id: id + '+', 'aria-label': `More ${label.toLowerCase()}`, disabled: value >= max, onclick: e => { e.preventDefault(); set(value + 1); } }, '+'));
}

function setWhen(mode, min) {
  if (mode === 'any') patchRequest({ departAfterMin: undefined, departBeforeMin: undefined, arriveByMin: undefined });
  else if (mode === 'depart') patchRequest({ departAfterMin: min, arriveByMin: undefined });
  else patchRequest({ arriveByMin: min, departAfterMin: undefined, departBeforeMin: undefined });
}

function patchRequest(patch) {
  state.request = mergePatch(state.request, patch);
  if (patch.toId && state.request.destPlaceId) {
    const p = placeById(state.request.destPlaceId);
    if (p && p.stationId !== patch.toId) state.request.destPlaceId = null;
  }
  state.issues = [];
  for (const k of Object.keys(patch)) if (state.confidence) delete state.confidence[k];
  resetDownstream();
  if (state.view === 'where') renderWhere(); else go(state.view);
}

function mergePatch(req, patch) {
  const out = { ...req };
  for (const [k, v] of Object.entries(patch || {})) {
    if (v && typeof v === 'object' && !Array.isArray(v) && ['prefs', 'passengers', 'priorities', 'return'].includes(k)) out[k] = { ...(req[k] || {}), ...v };
    else if (v === undefined) delete out[k];
    else out[k] = v;
  }
  return out;
}

// ---------- 2. plans ----------
function renderPlans() {
  const sec = $('v-plans');
  const r = state.request;
  const plan = getPlan();
  const opts = plan?.options || [];
  const pax = r.passengers || { adults: 1, children: 0 };
  const summary = `${stationName(r.fromId)} → ${stationName(r.toId)} · ${niceDate(r.date)} · ${pax.adults} adult${pax.adults > 1 ? 's' : ''}${pax.children ? `, ${pax.children} child${pax.children > 1 ? 'ren' : ''}` : ''}`;

  const prio = h('div', { class: 'seg', role: 'radiogroup', 'aria-label': 'Optimise for' },
    Object.entries(PRESETS).map(([k, v]) => h('button', {
      type: 'button', role: 'radio', class: 'press', 'aria-checked': String((state.prio || 'balanced') === k),
      onclick: () => { state.prio = k === 'balanced' && !state.prio ? null : k; state.explain = null; state.chosenId = null; renderPlans(); },
    }, v.label)));

  const ex = state.explain;
  const head = h('div', { class: 'card headline' },
    h('div', { class: 'cardhead' }, trainIcon('hlt'), ex ? sourceBadge(partSource(ex, 'headline')) : h('span', { class: 'src wait' }, '…'),
      ui.busy.explain ? h('span', { class: 'thinking' }, 'AI is writing…') : null),
    h('p', null, ex?.headline || `${opts.length} plans, from the most sleep to the cheapest.`));

  // shared time axis for the gantt bars
  let lo = Infinity, hi = -Infinity;
  for (const o of opts) {
    lo = Math.min(lo, (o.wake?.wakeMin ?? o.train.depMin) - 20);
    hi = Math.max(hi, o.arriveAtDestMin ?? o.train.arrMin);
  }
  const fujiSide = safe(() => E.fujiSide(r.fromId, r.toId));

  const cards = opts.map(o => optionCard(o, { lo, hi, fujiSide, why: ex?.perOption?.[o.id], src: ex && partSource(ex, `option ${o.id}`) }));

  const rej = plan?.rejected || [];
  const rejected = rej.length ? h('details', { class: 'rejected' },
    h('summary', null, `${rej.length} other train${rej.length > 1 ? 's' : ''} left out · why?`),
    h('ul', null, rej.slice(0, 40).map(x => h('li', null, h('b', null, trainLabel(x.trainId)), ' ', x.reason)))) : null;

  fill(sec,
    topbar('Plans', 'where'),
    h('p', { class: 'sub' }, summary),
    prio,
    head,
    opts.length ? h('div', { class: 'opts' }, cards) : h('div', { class: 'card empty' }, ui.planErr ? 'The planner hit an error with this trip. Go back and change a detail.' : 'No train fits these rules. Try a later arrival, another day or a higher budget.'),
    rejected,
    askBox(),
    h('p', { class: 'proto' }, 'Prototype: modelled fares, simulated seats. Nothing is booked.'));
  ensureExplain();
}

/** explainPlans reports 'mixed' when some sentences failed the grounding check; find which. */
function partSource(ex, prefix) {
  if (ex.source !== 'mixed') return ex.source;
  return (ex.diagnostics || []).some(d => String(d).startsWith(prefix + ':')) ? 'rules' : 'llm';
}

function trainLabel(id) {
  return String(id || '').replace(/^(\w)(\w*)-(\d+)$/, (_, a, b, n) => a.toUpperCase() + b + ' ' + n);
}

function optionCard(o, { lo, hi, fujiSide, why, src }) {
  const t = o.train;
  const w = o.wake || {};
  const span = Math.max(60, hi - lo);
  const x = m => `${(((m ?? lo) - lo) / span * 100).toFixed(2)}%`;
  const wd = (a, b) => `${(Math.max(0, (b ?? a) - a) / span * 100).toFixed(2)}%`;
  const dest = o.arriveAtDestMin ?? t.arrMin;
  const destPlace = placeById(state.request.destPlaceId);
  const fuji = (o.labels || []).includes('fuji') || (o.seats?.reasons || []).includes('fuji');
  const saving = num(o.facts?.saving_vs_standard);
  const gain = num(o.facts?.sleep_gain_min);
  const p10 = o.risk?.p10;
  const riskCls = p10 == null ? 'ok' : p10 < 0.05 ? 'ok' : p10 < 0.15 ? 'warn' : 'bad';
  const isChosen = o.id === state.chosenId;

  const bar = h('div', { class: 'gantt', 'aria-hidden': 'true' },
    h('i', { class: 'g-sleep', style: { left: '0', width: x(w.wakeMin) } }),
    w.leaveMin != null ? h('i', { class: 'g-prep', style: { left: x(w.wakeMin), width: wd(w.wakeMin, w.leaveMin) } }) : null,
    h('i', { class: 'g-walk', style: { left: x(w.leaveMin ?? w.wakeMin), width: wd(w.leaveMin ?? w.wakeMin, t.depMin) } }),
    h('i', { class: 'g-train', style: { left: x(t.depMin), width: wd(t.depMin, t.arrMin) } }),
    h('i', { class: 'g-walk', style: { left: x(t.arrMin), width: wd(t.arrMin, dest) } }));

  const tl = h('ol', { class: 'tl', 'aria-label': 'Timeline' },
    tlStep('wake', 'Wake', w.wakeMin),
    w.leaveMin != null && w.firstMileMin ? tlStep('leave', 'Leave', w.leaveMin) : null,
    tlStep('dep', `${stationName(t.fromId)}`, t.depMin),
    tlStep('arr', `${stationName(t.toId)}`, t.arrMin),
    dest !== t.arrMin ? tlStep('dest', destPlace ? destPlace.en : 'Door', dest) : null);

  return h('article', { class: 'card opt' + (isChosen ? ' chosen' : ''), 'aria-label': `${t.name}, ${yen(o.quote?.total)}` },
    h('div', { class: 'labels' }, (o.labels || []).map(l => {
      const [txt, c] = LABELS[l] || [l, 'night'];
      return h('span', { class: 'lab l-' + c }, l === 'fuji' ? fujiIcon() : null, txt);
    })),
    h('div', { class: 'optrow' },
      h('div', null,
        h('h3', null, t.name, h('small', null, ` ${dur(t.durationMin ?? (t.arrMin - t.depMin))}`)),
        h('p', { class: 'prod' }, o.quote?.productName || '', o.quote?.seatClass && o.quote.seatClass !== 'reserved' ? ` · ${o.quote.seatClass}` : '')),
      h('div', { class: 'price' },
        h('b', null, yen(o.quote?.total)),
        saving > 0 ? h('small', { class: 'save' }, `save ${yen(saving)}`) : h('small', null, 'standard fare'))),
    bar, tl,
    h('div', { class: 'pills' },
      gain > 0 ? h('span', { class: 'pill sleep' }, `+${dur(gain)} sleep`) : h('span', { class: 'pill ok' }, `Alarm ${hhmm(w.wakeMin)}`),
      h('span', { class: 'pill ' + riskCls, title: 'Chance of arriving 10+ minutes late' }, `Late risk ${pct(p10)}`),
      fuji && fujiSide ? h('span', { class: 'pill fuji' }, fujiIcon(), `Fuji, seat ${fujiSide}`) : null),
    why ? h('p', { class: 'why' }, sourceBadge(src), ' ', why) : null,
    h('button', { type: 'button', class: 'cta press' + (isChosen ? '' : ' alt'), onclick: () => chooseOption(o.id) }, isChosen ? 'Chosen · pick seats' : 'Choose this train'));
}

function tlStep(kind, label, min) {
  return h('li', { class: 'tl-' + kind }, h('b', null, hhmm(min)), h('span', null, label));
}

function num(v) { const n = typeof v === 'string' ? Number(v.replace(/[^\d.-]/g, '')) : v; return Number.isFinite(n) ? n : 0; }
function safe(f) { try { return f(); } catch { return null; } }

async function ensureExplain(force) {
  const plan = getPlan();
  if (!plan || !AI_C) return;
  const key = ui.planKey;
  ui.aiTried ||= {};
  if (!force && state.explain?.key === key && (!sampler || ui.aiTried[key])) return;
  if (ui.busy.explainKey === key && !force) return;
  ui.busy.explainKey = key;
  if (state.explain?.key !== key) {
    try {
      const fb = await AI_C.explainPlans(plan, null);
      if (ui.planKey !== key) return;
      state.explain = { ...fb, key, source: fb.source || 'rules' };
      if (state.view === 'plans') renderPlans();
    } catch (err) { console.warn('explain fallback failed', err); }
  }
  if (!sampler || ui.aiTried[key]) { ui.busy.explainKey = null; return; }
  ui.aiTried[key] = true;
  ui.busy.explain = true;
  if (state.view === 'plans') updateHeadlineBusy();
  try {
    const ai = await AI_C.explainPlans(plan, sampler);
    if (ui.planKey === key && ai) {
      state.explain = { ...ai, key };
      trace(ai.source === 'rules' ? 'rules' : 'model', `explained ${plan.options.length} plans (${ai.source})`);
      (ai.diagnostics || []).forEach(d => trace('check', d));
    }
  } catch (err) { console.warn('explain failed', err); }
  ui.busy.explain = false;
  ui.busy.explainKey = null;
  if (state.view === 'plans' && ui.planKey === key) renderPlans();
}

function updateHeadlineBusy() {
  const head = document.querySelector('#v-plans .headline .cardhead');
  if (head && !head.querySelector('.thinking')) head.append(h('span', { class: 'thinking' }, 'AI is writing…'));
}

function askBox() {
  const input = h('input', { id: 'askInput', type: 'text', enterkeyhint: 'send', placeholder: 'What if I leave later?', 'aria-label': 'Ask about these plans' });
  const form = h('form', { class: 'askbar small', onsubmit: e => { e.preventDefault(); const q = input.value.trim(); if (q) ask(q); } },
    input, h('button', { type: 'submit', class: 'go', 'aria-label': 'Ask' }, '?'));
  return h('section', { class: 'card ask', 'aria-label': 'Ask about these plans' },
    h('h2', null, 'Ask about these plans'),
    form,
    h('div', { class: 'examples tight' }, SUGGEST.map(q => h('button', { type: 'button', class: 'ex press', onclick: () => ask(q) }, q))),
    h('div', { class: 'qa', 'aria-live': 'polite' }, state.qa.slice().reverse().map(qaItem)));
}

function qaItem(item, i) {
  const idx = state.qa.length - 1 - i;
  return h('div', { class: 'qai' },
    h('p', { class: 'q' }, item.q),
    item.pending ? h('p', { class: 'a thinking' }, 'Checking the timetable…')
      : h('p', { class: 'a' }, sourceBadge(item.source), ' ', item.answer || 'No answer.'),
    item.patch && !item.applied ? h('button', { type: 'button', class: 'apply press', onclick: () => applyPatch(idx) }, `Apply: ${item.patchLabel || describePatch(item.patch)}`) : null,
    item.applied ? h('p', { class: 'applied' }, '✓ Applied') : null);
}

async function ask(q) {
  const plan = getPlan();
  if (!plan || !AI_C) return;
  const item = { q, pending: true };
  state.qa.push(item);
  renderPlans();
  $('askInput')?.focus({ preventScroll: true });
  let r = null;
  const opts = state.chosenId ? { selectedId: state.chosenId } : {};
  try { r = await AI_C.askConcierge(q, plan, sampler, opts); }
  catch (err) {
    console.warn('askConcierge failed', err);
    try { r = await AI_C.askConcierge(q, plan, null, opts); } catch { r = null; }
  }
  item.pending = false;
  item.answer = r?.answer || 'I could not answer that one. Try the “Optimise for” buttons above.';
  item.source = r?.source || (sampler ? 'llm' : 'rules');
  item.patch = r?.proposedRequestPatch && Object.keys(r.proposedRequestPatch).length ? r.proposedRequestPatch : null;
  item.patchLabel = r?.patchLabel || null;
  (r?.diagnostics || []).forEach(d => trace('check', d));
  trace(item.source === 'llm' ? 'model' : 'rules', `answered “${q.slice(0, 40)}”${item.patch ? ' + proposed change' : ''}`);
  if (state.view === 'plans') renderPlans();
}

function applyPatch(idx) {
  const item = state.qa[idx];
  if (!item?.patch) return;
  const qa = state.qa;
  state.request = AI_C.applyRequestPatch ? AI_C.applyRequestPatch(state.request, item.patch) : mergePatch(state.request, item.patch);
  item.applied = true;
  resetDownstream();
  state.qa = qa;
  toast(`Updated: ${item.patchLabel || describePatch(item.patch)}`);
  renderPlans();
  $('v-plans').scrollTop = 0;
}

function describePatch(p) {
  const parts = [];
  for (const [k, v] of Object.entries(p)) {
    if (k === 'departBeforeMin') parts.push(v == null ? 'no latest departure' : `leave before ${hhmm(v)}`);
    else if (k === 'departAfterMin') parts.push(v == null ? 'any departure time' : `leave after ${hhmm(v)}`);
    else if (k === 'arriveByMin') parts.push(v == null ? 'no arrival deadline' : `arrive by ${hhmm(v)}`);
    else if (k === 'date') parts.push(niceDate(v));
    else if (k === 'seatClass') parts.push((CLASSES.find(c => c[0] === v) || [, v])[1]);
    else if (k === 'budgetYen') parts.push(`budget ${yen(v)}`);
    else if (k === 'fromId') parts.push(`from ${stationName(v)}`);
    else if (k === 'toId') parts.push(`to ${stationName(v)}`);
    else if (k === 'homePlaceId') parts.push(`from ${placeById(v)?.en || 'the station'}`);
    else if (k === 'destPlaceId') parts.push(`to ${placeById(v)?.en || 'the station'}`);
    else if (k === 'passengers' && v) parts.push(`${v.adults ?? state.request.passengers?.adults} adults${v.children ? ` + ${v.children} kids` : ''}`);
    else if (k === 'prefs' && v) parts.push(Object.entries(v).map(([a, b]) => `${b ? '' : 'no '}${(PREFS.find(x => x[0] === a) || [, a])[1].toLowerCase()}`).join(', '));
    else if (k === 'priorities') parts.push('new priorities');
    else parts.push(k);
  }
  return parts.join(', ') || 'change';
}

function chooseOption(id) {
  state.chosenId = id;
  const o = chosen();
  const n = need();
  const rec = (o?.seats?.seatIds || []).slice(0, n);
  state.seatIds = rec;
  const cars = getCars();
  state.car = rec.length ? carOfSeat(rec[0]) : (cars?.find(c => carUsable(c, o.quote?.seatClass))?.no ?? 5);
  go('seats');
}

// ---------- 3. seats ----------
function getCars() {
  const o = chosen();
  if (!o || !E) return null;
  const key = o.train.id + '|' + state.request.date;
  if (key !== ui.carsKey) {
    ui.carsKey = key;
    try { ui.cars = E.seatMap(o.train, state.request.date); } catch (err) { console.warn('seatMap failed', err); ui.cars = null; }
  }
  return ui.cars;
}

function renderSeats() {
  const sec = $('v-seats');
  const o = chosen();
  const cars = getCars();
  const r = state.request;
  const n = need();
  const rec = o.seats?.seatIds || [];
  const fujiSide = safe(() => E.fujiSide(r.fromId, r.toId));
  const dir = safe(() => E.direction(r.fromId, r.toId)) || 'down';
  const same = rec.length && rec.slice(0, n).every(id => state.seatIds.includes(id));
  const reasons = (o.seats?.reasons || []).map(code => {
    if (code.startsWith('near-exit:')) return `Near the ${stationName(code.slice(10))} exit`;
    return REASONS[code] || code;
  });

  const recCard = h('div', { class: 'card reco' },
    h('div', { class: 'cardhead' }, h('h2', null, rec.length ? `Best seats: ${rec.slice(0, n).map(id => id.replace('-', ' · ')).join(', ')}` : 'Pick your seats'),
      sourceBadge('rules')),
    reasons.length ? h('div', { class: 'pills' }, reasons.map(t => h('span', { class: 'pill ok' }, t.startsWith('Mt Fuji') ? fujiIcon() : null, t))) : null,
    rec.length && !same ? h('button', { type: 'button', class: 'apply press', onclick: () => { state.seatIds = rec.slice(0, n); state.car = carOfSeat(rec[0]); renderSeats(); } }, 'Use the recommended seats') : null);

  const map = cars ? renderSeatMap({
    cars, car: state.car, selected: state.seatIds, recommended: rec, need: n,
    cls: o.quote?.seatClass || r.seatClass || 'reserved', fuji: fujiSide, dir, toName: stationName(r.toId),
    onCar: no => { state.car = no; renderSeats(); focusSel('.cars [aria-pressed=true]'); },
    onSeat: id => {
      const s = state.seatIds.slice();
      const i = s.indexOf(id);
      if (i >= 0) s.splice(i, 1); else { s.push(id); while (s.length > n) s.shift(); }
      state.seatIds = s;
      renderSeats();
      focusSel(`.seat[title^="Seat ${id.split('-')[1]}"]`);
    },
  }) : h('p', { class: 'card empty' }, 'Seat map unavailable for this train.');

  const ready = state.seatIds.length === n;
  fill(sec,
    topbar('Seats', 'plans'),
    h('p', { class: 'sub' }, `${o.train.name} · ${hhmm(o.train.depMin)} ${stationName(o.train.fromId)} → ${hhmm(o.train.arrMin)} ${stationName(o.train.toId)}`),
    recCard,
    h('div', { class: 'card mapcard' }, map),
    h('div', { class: 'sticky' }, h('button', { type: 'button', class: 'cta press', disabled: !ready, onclick: () => go('review') },
      ready ? `Review · ${state.seatIds.map(id => id.replace('-', '·')).join(', ')}` : `Pick ${n - state.seatIds.length} more seat${n - state.seatIds.length > 1 ? 's' : ''}`)));
  // scroll strip so the current car is visible
  const strip = sec.querySelector('.cars'), cur = strip?.querySelector('[aria-pressed=true]');
  if (strip && cur) strip.scrollLeft = cur.offsetLeft - strip.offsetLeft - strip.clientWidth / 2 + cur.offsetWidth / 2;
}

function focusSel(sel) {
  if (document.activeElement && document.activeElement !== document.body) {
    requestAnimationFrame(() => $('v-seats').querySelector(sel)?.focus({ preventScroll: true }));
  }
}

// ---------- 4. review ----------
function renderReview() {
  const sec = $('v-review');
  const o = chosen();
  const r = state.request;
  const q = o.quote || {};
  const t = o.train;
  const w = o.wake || {};
  const pax = r.passengers || { adults: 1, children: 0 };
  const std = q.product !== 'standard' ? safe(() => E.quote({ fromId: t.fromId, toId: t.toId, train: t, seatClass: q.seatClass || 'reserved', product: 'standard', passengers: pax, date: r.date, bookingDate: r.bookingDate || jstNow().today })) : null;
  const icBtn = h('button', {
    type: 'button', class: 'ic press', 'aria-pressed': String(state.ic),
    onclick: () => { state.ic = !state.ic; renderReview(); sec.querySelector('.ic')?.focus({ preventScroll: true }); },
  },
  h('span', { class: 'iccard', 'aria-hidden': 'true' }, h('i'), h('b', null, 'IC')),
  h('span', null, h('b', null, state.ic ? 'IC card ···· 4721 linked' : 'Link an IC card (mock)'),
    h('small', null, state.ic ? 'Tap it at the Shinkansen gate. No paper ticket.' : 'Without one you get a QR code to scan at the gate.')),
  h('span', { class: 'tick', 'aria-hidden': 'true' }, state.ic ? '✓' : '+'));

  fill(sec,
    topbar('Review', 'seats'),
    h('div', { class: 'card sumcard' },
      h('div', { class: 'sumroute' },
        h('div', null, h('b', null, hhmm(t.depMin)), h('span', null, stationName(t.fromId))),
        h('div', { class: 'sumline', 'aria-hidden': 'true' }, trainIcon('sumtrain'), h('small', null, dur(t.arrMin - t.depMin))),
        h('div', null, h('b', null, hhmm(t.arrMin)), h('span', null, stationName(t.toId)))),
      h('p', null, `${niceDate(r.date)} · ${t.name} · ${t.consist || 'N700S'}`),
      h('p', null, `Car ${carOfSeat(state.seatIds[0])} · Seats ${state.seatIds.map(id => id.split('-')[1]).join(', ')} · ${pax.adults} adult${pax.adults > 1 ? 's' : ''}${pax.children ? `, ${pax.children} child${pax.children > 1 ? 'ren' : ''}` : ''}`)),
    h('div', { class: 'card fare' },
      h('div', { class: 'cardhead' }, h('h2', null, q.productName || 'Fare'), h('span', { class: 'src rules' }, 'engine')),
      h('table', null,
        h('tbody', null,
          (q.breakdown || []).map(b => h('tr', null, h('td', null, b.label), h('td', null, yen(b.yen)))),
          h('tr', { class: 'total' }, h('td', null, 'Total'), h('td', null, yen(q.total))))),
      num(o.facts?.saving_vs_standard) > 0 ? h('p', { class: 'save' }, `You save ${yen(num(o.facts.saving_vs_standard))} against a standard ticket.`) : null,
      std ? h('details', { class: 'stdfare' },
        h('summary', null, `Standard ticket for this train: ${yen(std.total)}`),
        h('table', null, h('tbody', null, (std.breakdown || []).map(b => h('tr', null, h('td', null, b.label), h('td', null, yen(b.yen))))))) : null,
      q.bookBy ? h('p', { class: 'small' }, `Book by: ${q.bookBy}`) : null,
      (q.notes || []).length ? h('ul', { class: 'notes' }, q.notes.map(n => h('li', null, n))) : null),
    h('div', { class: 'card rules' },
      h('h2', null, 'If plans change'),
      h('dl', null,
        h('dt', null, 'Change'), h('dd', null, q.changeRule || '–'),
        h('dt', null, 'Refund'), h('dd', null, q.refundRule || '–'))),
    icBtn,
    h('div', { class: 'card alarmpre' },
      h('span', { class: 'bell', 'aria-hidden': 'true' }, '⏰'),
      h('p', null, h('b', null, `Shinkansleep alarm ${hhmm(w.wakeMin)}`), h('br'),
        `${placeById(r.homePlaceId) ? `Leave ${placeById(r.homePlaceId).en} ${hhmm(w.leaveMin)}, on` : 'On'} the platform by ${hhmm(w.platformByMin ?? t.depMin - 10)}. It moves later on its own if this train is delayed.`)),
    h('div', { class: 'sticky' }, h('button', { type: 'button', class: 'cta press confirm', id: 'confirmBtn', onclick: confirmBooking }, 'Confirm booking (prototype, nothing is charged)')));
}

function confirmBooking() {
  const o = chosen();
  const r = currentRequest();
  if (!o) return;
  const btn = $('confirmBtn');
  btn.disabled = true;
  btn.textContent = 'Booking…';
  const ref = 'SKS-' + hash(o.id + state.seatIds.join() + r.date).toString(36).toUpperCase().slice(0, 6).padStart(6, '0');
  state.booking = {
    ref, request: r, option: o, seatIds: state.seatIds.slice(), ic: state.ic,
    trainName: o.train.name, depMin: o.train.depMin, arrMin: o.train.arrMin,
    liveDelayMin: Math.max(0, (o.effectiveDepMin ?? o.train.depMin) - o.train.depMin), fromId: o.train.fromId, toId: o.train.toId,
    date: r.date, total: o.quote?.total, productName: o.quote?.productName,
    wakeMin: o.wake?.wakeMin, leaveMin: o.wake?.leaveMin, origWakeMin: o.wake?.wakeMin, liveDelayMin: 0,
  };
  state.rebook = null;
  state.disruption = { delayMin: 30, cancelled: false };
  ui.lastAlarm = null;
  trace('engine', `booked ${o.train.name}, seats ${state.seatIds.join(', ')} (simulated)`);
  fx.passBy(1, { big: true, onDone: () => { go('ticket'); toast(`Booked. Alarm set for ${hhmm(state.booking.wakeMin)}.`); } });
}

// ---------- 5. ticket ----------
// The core Shinkansleep promise: on a confirmed delay where you stay on your train, the alarm
// moves by itself. Switching trains is a proposal: the alarm moves when you tap Switch.
function alarmNow() {
  const b = state.booking;
  const rb = state.rebook;
  if (!rb) return { min: b.wakeMin, auto: false };
  if (state.disruption.cancelled) return { min: b.wakeMin, auto: false };
  const keep = (rb.options || []).find(o => isKeep(o, b));
  const nowMin = rb.nowMin ?? -Infinity;
  if (keep?.wake?.wakeMin != null && keep.wake.wakeMin >= nowMin) return { min: keep.wake.wakeMin, auto: true };
  return { min: b.wakeMin, auto: false };
}

function renderTicket() {
  const sec = $('v-ticket');
  const b = state.booking;
  const pax = b.request.passengers || { adults: 1, children: 0 };
  const car = carOfSeat(b.seatIds[0]);
  const alarm = alarmNow();
  const moved = alarm.min !== b.wakeMin;

  const gate = b.ic
    ? h('div', { class: 'gate' }, h('span', { class: 'iccard', 'aria-hidden': 'true' }, h('i'), h('b', null, 'IC')),
      h('p', null, h('b', null, 'Tap your IC card'), h('br'), 'at the Shinkansen gate. It is your ticket for all seats on this booking.'))
    : h('div', { class: 'gate' }, qr(b.ref), h('p', null, h('b', null, 'Scan this code'), h('br'), 'at the Shinkansen gate.'));

  const pass = h('article', { class: 'pass', 'aria-label': 'Ticketless pass' },
    h('div', { class: 'passtop' }, h('span', null, 'Shinkansleep · ticketless'), h('span', null, b.ref)),
    state.rebook ? h('p', { class: 'passlive' }, state.disruption.cancelled ? 'Cancelled · see rebook options below' : state.disruption.delayMin ? `Running ${state.disruption.delayMin} min late` : 'On time')
      : b.liveDelayMin ? h('p', { class: 'passlive' }, `Running ~${b.liveDelayMin} min late`) : null,
    h('div', { class: 'passroute' },
      h('div', null, h('b', null, hhmm(b.depMin)), h('span', null, stationName(b.fromId)), h('small', null, stationJa(b.fromId))),
      h('div', { class: 'passmid', 'aria-hidden': 'true' }, trainIcon('passtrain'), h('small', null, b.trainName)),
      h('div', null, h('b', null, hhmm(b.arrMin)), h('span', null, stationName(b.toId)), h('small', null, stationJa(b.toId)))),
    h('div', { class: 'passgrid' },
      h('div', null, h('small', null, 'Date'), h('b', null, niceDate(b.date))),
      h('div', null, h('small', null, 'Car'), h('b', null, String(car))),
      h('div', null, h('small', null, 'Seats'), h('b', null, b.seatIds.map(id => id.split('-')[1]).join(' '))),
      h('div', null, h('small', null, 'People'), h('b', null, `${pax.adults}${pax.children ? '+' + pax.children : ''}`))),
    h('p', { class: 'passprod' }, `${b.productName || ''} · ${yen(b.total)}`),
    h('div', { class: 'perf', 'aria-hidden': 'true' }),
    gate);

  const tiles = flipTiles(alarm.min);
  const alarmCard = h('div', { class: 'card alarm' + (moved ? ' moved' : '') },
    h('small', null, `Alarm · ${niceDate(b.date)}`),
    tiles,
    moved ? h('p', { class: 'pill sleep' }, `${alarm.min > b.wakeMin ? '+' : '−'}${dur(alarm.min - b.wakeMin)} sleep · was ${hhmm(b.wakeMin)}`) : null,
    h('p', { class: 'why' }, moved
      ? `Your train is running late, so the alarm moved to ${hhmm(alarm.min)}.`
      : state.rebook && !alarm.auto && state.rebook.alarm?.proposed
        ? `Alarm stays at ${hhmm(alarm.min)} until you pick a new train below.`
        : `Alarm set for ${hhmm(alarm.min)}, it shifts if your train is delayed.`),
    trainIcon('alarmtrain' + (moved ? ' napping' : '')));

  fill(sec,
    topbar("You're booked", null, h('span', { class: 'iconpad' })),
    pass,
    alarmCard,
    disruptionCard(),
    h('button', { type: 'button', class: 'cta alt press', onclick: newTrip }, 'Plan another trip'),
    h('p', { class: 'proto' }, 'Prototype: nothing was booked or charged.'));

  if (ui.lastAlarm != null && ui.lastAlarm !== alarm.min) {
    tiles.querySelectorAll('.tile').forEach((t, i) => setTimeout(() => t.classList.add('flip'), i * 70));
  }
  ui.lastAlarm = alarm.min;
}

function flipTiles(min) {
  const s = hhmm(min);
  return h('div', { class: 'board', role: 'img', 'aria-label': `Alarm ${s}` },
    [...s].map(ch => h('span', { class: ch === ':' ? 'tile colon' : 'tile' }, ch)));
}

function qr(seed) {
  let x = hash(seed);
  const n = 21, cells = [];
  const finder = (r, c) => (r < 7 && c < 7) || (r < 7 && c >= n - 7) || (r >= n - 7 && c < 7);
  for (let r = 0; r < n; r++) for (let c = 0; c < n; c++) {
    let on;
    if (finder(r, c)) {
      const rr = r >= n - 7 ? r - (n - 7) : r, cc = c >= n - 7 ? c - (n - 7) : c;
      on = rr === 0 || rr === 6 || cc === 0 || cc === 6 || (rr >= 2 && rr <= 4 && cc >= 2 && cc <= 4);
    } else { x ^= x << 13; x ^= x >>> 17; x ^= x << 5; on = (x >>> 0) % 2 === 0; }
    if (on) cells.push(`<rect x="${c}" y="${r}" width="1" height="1"/>`);
  }
  return icon(`<svg class="qr" viewBox="-1 -1 ${n + 2} ${n + 2}" aria-hidden="true"><rect x="-1" y="-1" width="${n + 2}" height="${n + 2}" fill="#fff"/><g fill="#13234a">${cells.join('')}</g></svg>`);
}

function disruptionCard() {
  const d = state.disruption;
  const rb = state.rebook;
  const out = h('output', { id: 'delayOut', for: 'delay' }, d.cancelled ? 'cancelled' : `+${d.delayMin} min`);
  const slider = h('input', {
    id: 'delay', type: 'range', min: '0', max: '180', step: '5', value: String(d.delayMin), disabled: d.cancelled,
    'aria-label': 'Delay in minutes',
    oninput: e => { d.delayMin = +e.target.value; out.textContent = `+${d.delayMin} min`; },
  });
  const cancel = h('button', {
    type: 'button', role: 'switch', class: 'toggle', 'aria-checked': String(d.cancelled), 'aria-label': 'Train cancelled',
    onclick: () => { d.cancelled = !d.cancelled; state.rebook = null; renderTicket(); $('v-ticket').querySelector('.toggle')?.focus({ preventScroll: true }); },
  });
  return h('section', { class: 'card disrupt', 'aria-label': 'Simulate disruption' },
    h('div', { class: 'cardhead' }, h('h2', null, 'Simulate disruption'), h('span', { class: 'hint' }, 'demo')),
    h('div', { class: 'drow' }, h('label', { for: 'delay' }, 'Delay'), out),
    slider,
    h('div', { class: 'drow' }, h('span', null, 'Train cancelled'), cancel),
    h('button', { type: 'button', class: 'cta press', id: 'runDis', disabled: !!ui.busy.rebook, onclick: runDisruption },
      ui.busy.rebook ? 'Disruption agent thinking…' : 'Run the disruption agent'),
    rb ? rebookView(rb) : null);
}

function isKeep(o, b) {
  return o.kind === 'stay' || o.kind === 'keep' || (!!o.train?.id && o.train.id === b.option?.train?.id);
}

function rebookView(rb) {
  const b = state.booking;
  const ruleText = rb.ruleText || (typeof rb.rule === 'string' ? rb.rule : rb.rule?.text || rb.rule?.summary || null);
  return h('div', { class: 'rebook', 'aria-live': 'polite' },
    h('p', { class: 'why' }, sourceBadge(rb.source), ' ', rb.summary || ''),
    ruleText ? h('p', { class: 'small rule' }, ruleText) : null,
    h('ol', { class: 'rbopts' }, (rb.options || []).map((o, i) => {
      const t = o.train || {};
      const stay = isKeep(o, b);
      const effDep = o.effectiveDepMin ?? t.depMin, effArr = o.effectiveArrMin ?? t.arrMin;
      const late = effDep - t.depMin;
      const gain = o.sleepGainMin ?? o.deltaSleepMin ?? 0;
      const kindTxt = stay ? 'Stay on your train' : o.kind === 'refund' ? 'Refund' : 'Switch';
      const flags = [
        gain ? `${gain > 0 ? '+' : '−'}${dur(gain)} sleep` : null,
        o.deltaYen > 0 ? `+${yen(o.deltaYen)}` : o.deltaYen < 0 ? `${yen(-o.deltaYen)} back` : 'no extra cost',
        o.meetsDeadline === false ? 'misses your arrival time' : null,
        o.feasible === false ? 'too soon to make it' : null,
      ].filter(Boolean).join(' · ');
      return h('li', { class: 'rbo' + (i === rb.recommendedIndex ? ' best' : '') + (o.feasible === false ? ' off' : '') },
        h('div', null,
          h('span', { class: 'lab ' + (i === rb.recommendedIndex ? 'l-green' : 'l-night') }, i === rb.recommendedIndex ? `Recommended · ${kindTxt}` : kindTxt),
          h('b', null, t.name || 'Train', late > 0 ? h('span', { class: 'late' }, ` +${late} min`) : null),
          h('small', null, late > 0 ? h('s', null, hhmm(t.depMin)) : null, late > 0 ? ' ' : null,
            `${hhmm(effDep)} → ${hhmm(effArr)}${state.booking.request.destPlaceId && o.arriveDestMin != null ? ` · door ${hhmm(o.arriveDestMin)}` : ''} · alarm ${hhmm(o.wake?.wakeMin)}`),
          h('small', null, flags),
          o.note && o.note !== 'stay' ? h('small', { class: 'note' }, o.note) : null),
        stay ? null : h('button', { type: 'button', class: 'apply press', disabled: o.feasible === false, onclick: () => switchTo(i) }, 'Switch'));
    })));
}

async function runDisruption() {
  if (!AI_D || !state.booking) return;
  const b = state.booking;
  const disruption = { delayMin: state.disruption.cancelled ? 0 : state.disruption.delayMin, cancelled: state.disruption.cancelled };
  const nowMin = Math.max(0, (b.wakeMin ?? b.depMin - 90) - 60);
  ui.busy.rebook = true;
  renderTicket();
  let r = null;
  try { r = await AI_D.proposeRebook({ option: b.option, request: b.request }, disruption, nowMin, sampler); }
  catch (err) {
    console.warn('proposeRebook failed', err);
    try { r = await AI_D.proposeRebook({ option: b.option, request: b.request }, disruption, nowMin, null); } catch (e2) { console.warn(e2); }
  }
  ui.busy.rebook = false;
  if (r) {
    state.rebook = { nowMin, summary: r.summary, options: r.options || [], recommendedIndex: r.recommendedIndex ?? 0, source: r.source || 'rules', rule: r.rule ?? null, ruleText: r.ruleText ?? null, alarm: r.alarm ?? null };
    (r.diagnostics || []).filter(d => d !== 'no-sampler').forEach(d => trace('check', d));
    trace(r.source === 'llm' ? 'model' : 'rules', `disruption ${disruption.cancelled ? 'cancelled' : '+' + disruption.delayMin + ' min'}: ${state.rebook.options.length} options`);
  } else {
    toast('The disruption agent could not run. Try again.');
  }
  renderTicket();
  const a = alarmNow();
  if (a.min !== b.wakeMin) toast(`Sleep in: alarm moved to ${hhmm(a.min)}.`);
  else if (state.rebook?.options?.length && state.disruption.cancelled) toast('Train cancelled. Pick a new train to move your alarm.');
  scrollInView($('v-ticket').querySelector('.alarm'));
}

function switchTo(i) {
  const b = state.booking;
  const o = state.rebook?.options?.[i];
  if (!o?.train) return;
  let seats = b.seatIds;
  try {
    const cars = E.seatMap(o.train, b.date);
    const recs = E.recommendSeats(cars, { ...(b.request.prefs || {}), cls: b.option.quote?.seatClass || 'reserved', nearExitAt: b.toId }, { fromId: b.fromId, toId: b.toId, together: b.seatIds.length });
    if (recs?.[0]?.seatIds?.length) seats = recs[0].seatIds.slice(0, b.seatIds.length);
  } catch (err) { console.warn('reseat failed', err); }
  Object.assign(b, {
    option: { ...b.option, train: o.train, wake: o.wake || b.option.wake },
    trainName: o.train.name, depMin: o.train.depMin, arrMin: o.train.arrMin,
    liveDelayMin: Math.max(0, (o.effectiveDepMin ?? o.train.depMin) - o.train.depMin),
    wakeMin: o.wake?.wakeMin ?? b.wakeMin, leaveMin: o.wake?.leaveMin ?? b.leaveMin,
    seatIds: seats, total: (b.total || 0) + (o.deltaYen || 0),
  });
  state.rebook = null;
  state.disruption = { delayMin: 0, cancelled: false };
  ui.lastAlarm = null;
  trace('engine', `rebooked to ${o.train.name}`);
  fx.passBy(-1);
  renderTicket();
  toast(`Switched to ${o.train.name}. Alarm ${hhmm(b.wakeMin)}.`);
}

function newTrip() {
  state.booking = null; state.rebook = null;
  resetDownstream();
  go('where');
  $('whereInput').focus({ preventScroll: true });
}

// ---------- misc ----------
function fill(el, ...kids) { el.replaceChildren(); el.append(...kids.flat().filter(k => k != null && k !== false)); }

let toastT;
function toast(s) {
  $('toastText').textContent = s;
  $('toast').classList.add('on');
  clearTimeout(toastT);
  toastT = setTimeout(() => $('toast').classList.remove('on'), 2600);
}

/** Scroll the phone view (not the page) so el's top is visible. */
function scrollInView(el, pad = 8) {
  const view = el?.closest('.view');
  if (!view) return;
  const top = el.getBoundingClientRect().top - view.getBoundingClientRect().top + view.scrollTop - pad;
  view.scrollTo({ top, behavior: smooth() });
}

function smooth() { return matchMedia('(prefers-reduced-motion: reduce)').matches ? 'auto' : 'smooth'; }
