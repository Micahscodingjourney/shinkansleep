// Disruption agent: a delay or cancellation on a booked train -> ranked rebook proposal + alarm shift.
//
// Ranking is deterministic (feasibility, deadline, sleep, arrival, cost, risk, weighted by the
// trip's own priorities). The model only words the summary, as a slot template over the facts of
// the recommended option; code fills and grounding-checks it. The alarm change is a PROPOSAL the
// user confirms (docs/AI.md principle 1: AI never moves an alarm by itself).

import * as defaultEngine from '../engine/index.js';
import { renderGrounded, fillSlots, slotsOf } from './grounding.js';
import { parseJsonLoose, withTimeout } from './intent.js';

export const DISRUPTION_PROMPT_VERSION = 'disruption-v2';

const fmtTime = (min) => {
  if (min == null || !isFinite(min)) return null;
  const t = ((Math.round(min) % 1440) + 1440) % 1440;
  return `${String(Math.floor(t / 60)).padStart(2, '0')}:${String(t % 60).padStart(2, '0')}`;
};
const MIN_ALARM_LEAD = 5; // a proposed alarm must be at least 5 min in the future to be applicable

/**
 * @param {{ option: object, request: object }} booking
 * @param {{ delayMin: number, cancelled?: boolean, cause?: string }} disruption
 * @param {number} nowMin minutes since 00:00 of the travel date
 * @param {*} sampler
 * @param {{ engine?: object, lang?: 'en'|'ja', timeoutMs?: number }} [opts]
 * @returns {Promise<{ summary: string, options: object[], recommendedIndex: number, rule: any, alarm: object|null, source: 'llm'|'rules', diagnostics: string[] }>}
 */
export async function proposeRebook(booking, disruption, nowMin, sampler, opts = {}) {
  const engine = opts.engine || defaultEngine;
  const lang = opts.lang || 'en';
  const ranked = rankRebook(booking, disruption, nowMin, engine);
  const { options, recommendedIndex, rule, expressRefundYen } = ranked;
  const rec = options[recommendedIndex] || null;
  const facts = summaryFacts(booking, disruption, rec, options, nowMin);
  if (expressRefundYen > 0) facts.express_refund_yen = expressRefundYen;
  const alarm = rec ? alarmProposal(booking, rec, nowMin) : null;
  const ruleText = typeof rule === 'string' ? rule : rule?.text || rule?.summary || null;

  const fallback = fallbackSummary(facts, disruption, rec, lang);
  if (!sampler || !rec) {
    return { summary: fallback, options, recommendedIndex, rule, ruleText, alarm, facts, source: 'rules', diagnostics: sampler ? ['no-options'] : ['no-sampler'] };
  }
  const diagnostics = [];
  try {
    const raw = await withTimeout(callJson(sampler, disruptionPrompt(facts, disruption, options, lang), { modelTier: 'quick' }), opts.timeoutMs ?? 6000);
    const tpl = raw?.summary;
    const r = typeof tpl === 'string'
      ? renderGrounded(tpl, facts, { lang, allowDisruptionWords: !!disruption?.cancelled, allowedStations: [booking.request?.fromId, booking.request?.toId], maxLength: 260 })
      : { ok: false, violations: ['missing summary'] };
    if (r.ok) return { summary: r.text, options, recommendedIndex, rule, ruleText, alarm, facts, source: 'llm', diagnostics, promptVersion: DISRUPTION_PROMPT_VERSION };
    diagnostics.push(...r.violations);
  } catch (e) {
    diagnostics.push(`llm-error:${e?.code || e?.message || e}`);
  }
  return { summary: fallback, options, recommendedIndex, rule, ruleText, alarm, facts, source: 'rules', diagnostics };
}

/**
 * Deterministic ranking of the engine's rebook options (plus "stay on the delayed train" when the
 * engine does not list it). Exported for tests and the UI.
 */
export function rankRebook(booking, disruption, nowMin, engine = defaultEngine) {
  const request = booking.request || {};
  const booked = booking.option || {};
  const res = engine.rebookOptions(booking, disruption, nowMin) || { options: [] };
  let raw = [...(res.options || [])];
  const delay = Math.max(0, disruption?.delayMin || 0);

  const isSameTrain = (o) => o.train?.id && o.train.id === booked.train?.id;
  if (!disruption?.cancelled && delay > 0 && !raw.some(isSameTrain) && booked.train) {
    const shifted = shiftTrain(booked.train, delay);
    let wake = null;
    try { wake = engine.wakePlan({ train: shifted, home: homeOf(request, engine) }); } catch { /* no wake */ }
    raw.unshift({ train: shifted, wake, deltaYen: 0, deltaSleepMin: wake && booked.wake ? wake.wakeMin - booked.wake.wakeMin : delay, note: 'stay', kind: 'stay' });
  }

  const pr = { price: 0.5, sleep: 0.5, speed: 0.5, comfort: 0.3, reliability: 0.5, ...(request.priorities || {}) };
  const currentWake = booked.wake?.wakeMin ?? null;
  const stillAsleep = currentWake == null || nowMin < currentWake;
  const lastMile = lastMileMin(request, engine);

  const scored = raw.map((o, i) => {
    const t = o.train || {};
    const stay = o.kind === 'stay' || o.kind === 'keep' || isSameTrain(o);
    // engine/rebook.js keeps the booked train object and reports the delayed times separately
    const depMin = o.effectiveDepMin ?? t.depMin ?? null;
    const arrMin = o.effectiveArrMin ?? t.arrMin ?? null;
    const arriveDest = arrMin != null ? arrMin + lastMile : null;
    const leaveMin = o.wake?.leaveMin ?? null;
    const feasible = (leaveMin == null || leaveMin >= nowMin) && (depMin == null || depMin >= nowMin);
    const meetsDeadline = request.arriveByMin == null || arriveDest == null ? (typeof o.meetsArriveBy === 'boolean' && request.arriveByMin != null ? o.meetsArriveBy : null) : arriveDest <= request.arriveByMin;
    const sleepGain = stillAsleep && o.wake?.wakeMin != null && currentWake != null ? Math.max(0, o.wake.wakeMin - currentWake) : 0;
    const bookedArrive = (booked.train?.arrMin ?? arrMin) + lastMile;
    const lateness = arriveDest != null ? Math.max(0, arriveDest - bookedArrive) : 0;
    const deltaYen = o.deltaYen ?? 0;
    let risk = null;
    try { risk = engine.delayRisk?.(t, request.date, {}) || null; } catch { /* optional */ }
    let pMiss = null;
    if (risk && request.arriveByMin != null && engine.missProbability && arrMin != null) {
      try { pMiss = engine.missProbability(arrMin, request.arriveByMin - lastMile, risk); } catch { /* optional */ }
    }
    // A delayed train that is already late tends to lose more time: small extra risk for "stay".
    const riskPenalty = (pMiss ?? risk?.p10 ?? 0) * 60 + (stay && delay >= 30 ? 10 : 0);
    let score = 0;
    score += pr.sleep * Math.min(sleepGain, 120);
    score -= pr.speed * lateness * 0.8;
    score -= pr.price * Math.max(0, deltaYen) / 100;
    score += pr.price * Math.max(0, -deltaYen) / 200;
    score -= pr.reliability * riskPenalty;
    if (stay) score += 5; // no change needed: fewer steps, seat kept
    if (meetsDeadline === false) score -= 1000;
    if (!feasible) score -= 5000;
    // Hand the UI a train object with the delayed times (engine 'keep' keeps the scheduled one).
    const train = stay && depMin != null && t.depMin != null && depMin !== t.depMin && !t.delayMin ? shiftTrain(t, depMin - t.depMin) : t;
    return {
      ...o,
      train,
      scheduledTrain: train !== t ? t : undefined,
      kind: stay ? 'stay' : o.kind === 'change' ? 'switch' : o.kind || (deltaYen < 0 ? 'refund' : 'switch'),
      engineKind: o.kind ?? null,
      depMin,
      arrMin,
      index: i,
      feasible,
      meetsDeadline,
      arriveDestMin: arriveDest,
      sleepGainMin: sleepGain,
      latenessMin: lateness,
      pMissDeadline: pMiss,
      score: Math.round(score * 10) / 10,
      facts: optionFacts(o, depMin, arrMin, arriveDest, sleepGain, deltaYen),
    };
  });
  const options = scored.sort((a, b) => b.score - a.score || (a.depMin ?? 0) - (b.depMin ?? 0)).slice(0, 5);
  const recommendedIndex = options.length ? 0 : -1;
  return { options, recommendedIndex, rule: res.rule ?? null, expressRefundYen: res.expressRefundYen ?? 0 };
}

function shiftTrain(train, delay) {
  return {
    ...train,
    depMin: train.depMin + delay,
    arrMin: train.arrMin + delay,
    delayMin: delay,
    stops: (train.stops || []).map((s) => ({ ...s, arrMin: s.arrMin == null ? null : s.arrMin + delay, depMin: s.depMin == null ? null : s.depMin + delay })),
  };
}
function homeOf(request, engine) {
  return request.homePlaceId ? (engine.PLACES || []).find((p) => p.id === request.homePlaceId) || null : null;
}
function lastMileMin(request, engine) {
  if (!request.destPlaceId) return 0;
  return (engine.PLACES || []).find((p) => p.id === request.destPlaceId)?.minutes || 0;
}

function optionFacts(o, depMin, arrMin, arriveDest, sleepGain, deltaYen) {
  const t = o.train || {};
  const f = {
    train_name: t.name,
    dep_time: fmtTime(depMin),
    arr_time: fmtTime(arrMin),
  };
  if (t.depMin != null && depMin !== t.depMin) f.scheduled_dep_time = fmtTime(t.depMin);
  if (o.wake?.wakeMin != null) f.wake_time = fmtTime(o.wake.wakeMin);
  if (arriveDest != null) f.arrive_dest_time = fmtTime(arriveDest);
  if (sleepGain) f.sleep_gain_min = sleepGain;
  if (deltaYen > 0) f.extra_cost_yen = deltaYen;
  if (deltaYen < 0) f.refund_yen = -deltaYen;
  return f;
}

function summaryFacts(booking, disruption, rec, options, nowMin) {
  const f = {
    booked_train_name: booking.option?.train?.name,
    booked_dep_time: fmtTime(booking.option?.train?.depMin),
    delay_min: disruption?.delayMin || 0,
    status: disruption?.cancelled ? 'cancelled' : 'delayed',
    n_options: options.length,
  };
  if (booking.option?.wake?.wakeMin != null) f.current_wake_time = fmtTime(booking.option.wake.wakeMin);
  if (rec) for (const [k, v] of Object.entries(rec.facts)) if (v != null) f[`rec_${k}`] = v;
  if (booking.request?.arriveByMin != null) f.arrive_by_time = fmtTime(booking.request.arriveByMin);
  if (rec?.kind) f.rec_kind = rec.kind;
  if (!f.delay_min) delete f.delay_min;
  return f;
}

/** Alarm change proposal for the recommended option. Never applied here. */
export function alarmProposal(booking, rec, nowMin) {
  const current = booking.option?.wake?.wakeMin ?? null;
  const proposed = rec.wake?.wakeMin ?? null;
  if (current == null || proposed == null) return null;
  const awake = nowMin >= current;
  return {
    currentMin: current,
    proposedMin: proposed,
    current: fmtTime(current),
    proposed: fmtTime(proposed),
    deltaMin: proposed - current,
    // Applicable only if the new alarm is still ahead of us and the user has not already woken up
    // (an alarm that already rang cannot give sleep back).
    applicable: !awake && proposed >= nowMin + MIN_ALARM_LEAD,
    requiresConfirmation: true,
  };
}

const TPL = {
  en: {
    stay: ['{booked_train_name} is running {delay_min} late, so the express fee ({express_refund_yen}) is refunded. Stay on it: sleep until {rec_wake_time} ({rec_sleep_gain_min} more), arrive {rec_arrive_dest_time}.', '{booked_train_name} is running {delay_min} late. Stay on it: you can sleep until {rec_wake_time} ({rec_sleep_gain_min} more) and still arrive {rec_arrive_dest_time}.', '{booked_train_name} is running {delay_min} late. Staying on it is the best choice; it now arrives {rec_arr_time}.'],
    switch: ['{booked_train_name} is running {delay_min} late. Switch to {rec_train_name} at {rec_dep_time}: arrive {rec_arrive_dest_time}, alarm {rec_wake_time}.', 'Switch to {rec_train_name} at {rec_dep_time}, arriving {rec_arr_time}.'],
    cancelled: ['{booked_train_name} is cancelled. Best move: {rec_train_name} at {rec_dep_time}, arriving {rec_arrive_dest_time}; alarm {rec_wake_time}.', '{booked_train_name} is cancelled. Best move: {rec_train_name} at {rec_dep_time}.'],
  },
  ja: {
    stay: ['{booked_train_name}は{delay_min}遅れのため特急料金{express_refund_yen}が払い戻されます。このまま乗れば{rec_wake_time}まで眠れて、{rec_arrive_dest_time}に到着。', '{booked_train_name}は{delay_min}遅れ。このまま乗れば{rec_wake_time}まで眠れて（{rec_sleep_gain_min}長く）、{rec_arrive_dest_time}に到着。', '{booked_train_name}は{delay_min}遅れ。このまま乗るのが最善、{rec_arr_time}着。'],
    switch: ['{booked_train_name}は{delay_min}遅れ。{rec_train_name}（{rec_dep_time}発）に変更すれば{rec_arrive_dest_time}着、起床{rec_wake_time}。', '{rec_train_name}（{rec_dep_time}発、{rec_arr_time}着）に変更。'],
    cancelled: ['{booked_train_name}は運休。{rec_train_name}（{rec_dep_time}発）で{rec_arrive_dest_time}着、起床{rec_wake_time}。', '{booked_train_name}は運休。{rec_train_name}（{rec_dep_time}発）へ。'],
  },
};

function fallbackSummary(facts, disruption, rec, lang) {
  const L = TPL[lang] || TPL.en;
  if (!rec) return lang === 'ja' ? '代わりの列車が見つかりません。駅係員にご相談ください。' : 'No alternative train found. Ask station staff.';
  const set = disruption?.cancelled ? L.cancelled : rec.kind === 'stay' ? L.stay : L.switch;
  for (const t of set) {
    if (slotsOf(t).every((k) => facts[k] != null)) {
      try { return fillSlots(t, facts, { lang }); } catch { /* next */ }
    }
  }
  return fillSlots(set[set.length - 1].replace(/\{[a-z_]+\}/g, (m) => (facts[m.slice(1, -1)] != null ? m : '')), facts, { lang });
}

function disruptionPrompt(facts, disruption, options, lang) {
  const brief = options.map((o, i) => ({ rank: i + 1, kind: o.kind, meets_deadline: o.meetsDeadline, feasible: o.feasible }));
  return [
    `You write the one or two sentence alert a sleepy traveller sees when their Shinkansen is disrupted. promptVersion=${DISRUPTION_PROMPT_VERSION}. Language: ${lang === 'ja' ? 'Japanese' : 'English'}.`,
    'The ranking is already decided by code; recommend rank 1 and say what the traveller gains (sleep, arrival) in plain words.',
    'Never write digits, number words, times or prices: use only {fact_key} slots from facts. Code fills and checks them. No promises, no guarantees.',
    disruption?.cancelled ? 'The train is cancelled.' : 'The train is delayed, not cancelled: never say cancelled or suspended.',
    'Output JSON only: {"summary": string}.',
    `Example: {"summary":"{booked_train_name} is running {delay_min} late. Stay in bed: your alarm can move to {rec_wake_time} and you still arrive {rec_arrive_dest_time}."}`,
    '',
    `facts: ${JSON.stringify(facts)}`,
    `ranking: ${JSON.stringify(brief)}`,
  ].join('\n');
}

async function callJson(sampler, prompt, opts) {
  if (typeof sampler.json === 'function') return sampler.json(prompt, opts);
  const r = await sampler(prompt, opts);
  return parseJsonLoose(r?.text);
}
