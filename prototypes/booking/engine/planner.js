/**
 * Trip planner: hard constraints -> multi-objective scores -> Pareto frontier -> labelled options.
 *
 * Objectives (all per option): price (total yen, lower better), sleep (wake time, later better),
 * speed (door-to-door duration on the train, lower better), reliability (P(late) or P(miss arriveBy),
 * lower better), comfort (seat match + train type + emptiness + class, higher better).
 * Scores are min-max normalised over the feasible candidates, so 1 = best in this search.
 */
import { trainsBetween } from './timetable.js';
import { bestQuotes } from './fares.js';
import { seatMap, recommendSeats, loadFactor, fujiSide } from './seats.js';
import { delayRisk, missProbability } from './risk.js';
import { wakePlan } from './sleep.js';
import { placeById } from './places.js';
import { stationById } from './stations.js';
import { fmt, fmtDuration } from './time.js';

/**
 * @typedef {import('./seats.js').SeatClass} SeatClass
 * @typedef {{ price: number, sleep: number, speed: number, comfort: number, reliability: number }} Priorities
 * @typedef {{
 *   fromId: string, toId: string, date: string, passengers: { adults: number, children: number },
 *   departAfterMin?: number, arriveByMin?: number, seatClass?: SeatClass, budgetYen?: number,
 *   homePlaceId?: string, destPlaceId?: string,
 *   prefs?: { fuji?: boolean, window?: boolean, aisle?: boolean, quiet?: boolean, oversized?: boolean, together?: boolean, nearExitAt?: string, work?: boolean },
 *   priorities?: Partial<Priorities>, bookingDate?: string,
 *   return?: { date: string, departAfterMin?: number, arriveByMin?: number } | null,
 *   weather?: import('./risk.js').Weather, windowMin?: number, prepMin?: number, bufferMin?: number,
 *   memberships?: Array<'smartex'|'ex'>,
 * }} TripRequest
 * Additive fields (not in the original CONTRACT): weather, windowMin (default 180 when only departAfterMin
 * is set), prepMin/bufferMin (wake plan), memberships (default ['smartex']: the free smartEX account is
 * assumed; EX予約 member prices are only offered when 'ex' is listed), prefs.nearExitAt / prefs.work.
 * @typedef {{ id: string, labels: string[], train: import('./timetable.js').Train, quote: import('./fares.js').Quote,
 *   seats: import('./seats.js').Recommendation|null, wake: import('./sleep.js').WakePlan, risk: import('./risk.js').Risk,
 *   arriveAtDestMin: number, missProbability: number|null,
 *   scores: Priorities & { total: number }, dominated: boolean, facts: Record<string, string|number> }} Option
 * @typedef {{ request: TripRequest, options: Option[], rejected: { trainId: string, reason: string }[],
 *   outbound: Option[], inbound?: Option[], inboundRejected?: { trainId: string, reason: string }[] }} PlanResult
 */

export const DEFAULT_PRIORITIES = { price: 0.5, sleep: 0.5, speed: 0.5, comfort: 0.5, reliability: 0.5 };
/** With only "depart after", search this many minutes of departures (a morning trip stays a morning trip). */
export const DEFAULT_WINDOW_MIN = 180;
const MAX_OPTIONS = 6;
const COMFORT_TYPE = { nozomi: 0.6, mizuho: 0.6, hikari: 0.5, sakura: 0.55, kodama: 0.4 };

/**
 * @param {number[]} xs @param {boolean} higherBetter
 * @returns {(x: number) => number}
 */
function normaliser(xs, higherBetter) {
  const lo = Math.min(...xs);
  const hi = Math.max(...xs);
  if (hi - lo < 1e-9) return () => 1;
  return (x) => (higherBetter ? (x - lo) / (hi - lo) : (hi - x) / (hi - lo));
}

/**
 * Plan one direction.
 * @param {TripRequest} req
 * @param {{ fromId: string, toId: string, date: string, departAfterMin?: number, arriveByMin?: number,
 *   startPlace: any, endPlace: any }} leg
 */
function planLeg(req, leg) {
  const passengers = { adults: req.passengers?.adults ?? 1, children: req.passengers?.children ?? 0 };
  const pax = passengers.adults + passengers.children;
  const seatClass = req.seatClass ?? 'reserved';
  const prefs = req.prefs ?? {};
  const w = { ...DEFAULT_PRIORITIES, ...(req.priorities ?? {}) };
  const bookingDate = req.bookingDate ?? leg.date;
  const memberships = req.memberships ?? ['smartex'];
  /** @param {string} product */
  const usable = (product) => {
    if (product === 'standard') return true;
    if (product === 'ex-reserve') return memberships.includes('ex');
    return memberships.includes('smartex') || memberships.includes('ex');
  };
  const lastMile = leg.endPlace?.minutes ?? 0;
  const afterMin = leg.departAfterMin ?? 0;
  let beforeMin = 1440 * 1.25;
  if (leg.arriveByMin != null) beforeMin = leg.arriveByMin;
  else if (leg.departAfterMin != null) beforeMin = afterMin + (req.windowMin ?? DEFAULT_WINDOW_MIN);

  /** @type {{ trainId: string, reason: string }[]} */
  const rejected = [];
  const cands = [];
  for (const train of trainsBetween(leg.date, leg.fromId, leg.toId, { afterMin, beforeMin })) {
    const arriveAtDestMin = train.arrMin + lastMile;
    if (leg.arriveByMin != null && arriveAtDestMin > leg.arriveByMin) {
      rejected.push({ trainId: train.id, reason: `arrives-too-late: ${fmt(arriveAtDestMin)} at destination, need ${fmt(leg.arriveByMin)}` });
      continue;
    }
    const quotes = bestQuotes({ fromId: leg.fromId, toId: leg.toId, train, seatClass, passengers, date: leg.date, bookingDate });
    const eligible = quotes.filter((q) => q.eligible && usable(q.product));
    if (!eligible.length) {
      rejected.push({ trainId: train.id, reason: `no-eligible-product: ${quotes.find((q) => q.product === 'standard')?.reason ?? 'not bookable'}` });
      continue;
    }
    const affordable = req.budgetYen != null ? eligible.filter((q) => q.total <= req.budgetYen) : eligible;
    if (!affordable.length) {
      rejected.push({ trainId: train.id, reason: `over-budget: cheapest ${eligible[0].total} yen > ${req.budgetYen} yen` });
      continue;
    }
    const quote = affordable[0];
    const standard = quotes.find((q) => q.product === 'standard');
    let seats = null;
    let cars = null;
    if (seatClass === 'reserved' || seatClass === 'green') {
      cars = seatMap(train, leg.date);
      const recs = recommendSeats(cars, { ...prefs, cls: seatClass }, { fromId: leg.fromId, toId: leg.toId, together: prefs.together === false ? 1 : pax });
      if (!recs.length) {
        rejected.push({ trainId: train.id, reason: pax > 1 ? 'sold-out: no seats together' : 'sold-out' });
        continue;
      }
      seats = recs[0];
    }
    const wake = wakePlan({ train, home: leg.startPlace, prepMin: req.prepMin, bufferMin: req.bufferMin });
    const risk = delayRisk(train, leg.date, { weather: req.weather });
    const missP = leg.arriveByMin != null ? missProbability(train.arrMin, leg.arriveByMin - lastMile, risk) : null;
    const lf = loadFactor(train, leg.date);
    let comfort = COMFORT_TYPE[train.type] + (1 - lf) * 0.3 + (train.consist === 'N700S' ? 0.05 : 0);
    if (seatClass === 'green') comfort += 0.3;
    if (seats) comfort += Math.min(0.4, seats.reasons.filter((r) => r !== 'together').length * 0.1) + (seats.reasons.includes('together') ? 0.05 : 0);
    cands.push({ train, quote, standard, seats, wake, risk, missP, arriveAtDestMin, comfort, lf });
  }
  if (!cands.length) return { options: [], rejected };

  const SLEEP_SATURATION_MIN = 7 * 60 + 30;
  const relOf = (/** @type {any} */ c) => (c.missP ?? c.risk.p10);
  // Scales are anchored to meaningful units rather than pure min-max, so tiny differences do not
  // swing the score: 30% more expensive = 0 price score, 60 min slower = 0 speed score,
  // 25% chance of being late = 0 reliability, comfort on a fixed 0.4..1.3 raw scale.
  // Sleep: minutes gained over a 60+ min range.
  const minPrice = Math.min(...cands.map((c) => c.quote.total));
  const minDur = Math.min(...cands.map((c) => c.train.durationMin));
  // Sleep has diminishing value: an alarm after SLEEP_SATURATION_MIN (07:30) is not "more sleep"
  // worth trading arrival time for, so the balanced pick doesn't drift to the last train in the
  // window. 'most-sleep' still labels the truly latest alarm. MODEL (product choice).
  const sleepWake = (/** @type {any} */ c) => Math.min(c.wake.wakeMin, SLEEP_SATURATION_MIN);
  const wakes = cands.map(sleepWake);
  const minWake0 = Math.min(...wakes);
  const wakeRange = Math.max(60, Math.max(...wakes) - minWake0);
  const minArrive = Math.min(...cands.map((c) => c.arriveAtDestMin));
  const arriveRange = Math.max(120, Math.max(...cands.map((c) => c.arriveAtDestMin)) - minArrive);
  const clamp01 = (/** @type {number} */ x) => Math.max(0, Math.min(1, x));
  const wsum = w.price + w.sleep + w.speed + w.comfort + w.reliability || 1;
  for (const c of cands) {
    const s = {
      price: clamp01(1 - (c.quote.total - minPrice) / (minPrice * 0.3)),
      sleep: clamp01((sleepWake(c) - minWake0) / wakeRange),
      // Without a deadline, "speed" also values arriving earlier (more of the day at the destination):
      // 60% time on board, 40% arrival within the search window. MODEL (product choice).
      speed: leg.arriveByMin != null ? clamp01(1 - (c.train.durationMin - minDur) / 60)
        : 0.6 * clamp01(1 - (c.train.durationMin - minDur) / 60) + 0.4 * clamp01(1 - (c.arriveAtDestMin - minArrive) / arriveRange),
      comfort: clamp01((c.comfort - 0.4) / 0.9),
      reliability: clamp01(1 - relOf(c) / 0.25),
    };
    const total = (w.price * s.price + w.sleep * s.sleep + w.speed * s.speed + w.comfort * s.comfort + w.reliability * s.reliability) / wsum;
    c.scores = Object.fromEntries(Object.entries({ ...s, total }).map(([k, v]) => [k, Math.round(v * 1000) / 1000]));
    c.vec = [c.quote.total, -c.wake.wakeMin, c.train.durationMin, Math.round(relOf(c) * 100) / 100, -Math.round(c.comfort * 1000) / 1000];
    if (leg.arriveByMin == null) c.vec.push(c.arriveAtDestMin); // earlier arrival is a real benefit too
  }
  for (const c of cands) {
    c.dominated = cands.some((o) => o !== c && o.vec.every((v, i) => v <= c.vec[i]) && o.vec.some((v, i) => v < c.vec[i]));
  }

  /** @param {(a: any, b: any) => number} cmp */
  const best = (cmp, pool = cands) => [...pool].sort(cmp)[0];
  const labels = new Map(cands.map((c) => [c, /** @type {string[]} */ ([])]));
  const cheapest = best((a, b) => a.quote.total - b.quote.total || b.wake.wakeMin - a.wake.wakeMin);
  const mostSleep = best((a, b) => b.wake.wakeMin - a.wake.wakeMin || a.quote.total - b.quote.total);
  const fastest = best((a, b) => a.train.durationMin - b.train.durationMin || b.wake.wakeMin - a.wake.wakeMin);
  const balanced = best((a, b) => b.scores.total - a.scores.total || a.train.depMin - b.train.depMin);
  const r2 = (/** @type {any} */ c) => Math.round(relOf(c) * 100);
  const safest = best((a, b) => r2(a) - r2(b) || b.wake.wakeMin - a.wake.wakeMin);
  labels.get(balanced).push('balanced');
  labels.get(cheapest).push('cheapest');
  labels.get(mostSleep).push('most-sleep');
  labels.get(fastest).push('fastest');
  if (prefs.fuji) {
    const fujiPool = cands.filter((c) => c.seats?.reasons.includes('fuji'));
    if (fujiPool.length) labels.get(best((a, b) => b.scores.total - a.scores.total, fujiPool)).push('fuji');
  }
  labels.get(safest).push('safest');

  const chosen = new Set(cands.filter((c) => labels.get(c).length));
  const rest = [...cands].filter((c) => !chosen.has(c)).sort((a, b) => Number(a.dominated) - Number(b.dominated) || b.scores.total - a.scores.total);
  for (const c of rest) {
    if (chosen.size >= MAX_OPTIONS) break;
    if (!c.dominated || chosen.size < 3) chosen.add(c);
  }
  const minWake = Math.min(...cands.map((c) => c.wake.wakeMin));
  const fromName = stationById(leg.fromId).en;
  const toName = stationById(leg.toId).en;
  const fside = fujiSide(leg.fromId, leg.toId);

  /** @type {Option[]} */
  const options = [...chosen]
    .sort((a, b) => Number(a.dominated) - Number(b.dominated) || b.scores.total - a.scores.total || a.train.depMin - b.train.depMin)
    .map((c) => {
      const t = c.train;
      /** @type {Record<string, string|number>} */
      const facts = {
        train_name: t.name, train_type: t.type, consist: t.consist, date: leg.date,
        from_name: fromName, to_name: toName,
        dep_time: fmt(t.depMin), arr_time: fmt(t.arrMin), duration_min: t.durationMin, duration_text: fmtDuration(t.durationMin),
        arrive_dest_time: fmt(c.arriveAtDestMin), last_mile_min: lastMile,
        wake_time: fmt(c.wake.wakeMin), leave_time: fmt(c.wake.leaveMin), platform_by_time: fmt(c.wake.platformByMin),
        first_mile_min: c.wake.firstMileMin, sleep_gain_min: c.wake.wakeMin - minWake,
        product_name: c.quote.productName, seat_class: c.quote.seatClass,
        price_total: c.quote.total, price_per_adult: c.quote.perAdult, price_per_child: c.quote.perChild,
        standard_total: c.standard?.total ?? c.quote.total, saving_vs_standard: (c.standard?.total ?? c.quote.total) - c.quote.total,
        adults: passengers.adults, children: passengers.children,
        p_late_10: Math.round(c.risk.p10 * 100), p_late_30: Math.round(c.risk.p30 * 100), expected_delay_min: c.risk.expectedMin,
        occupancy_pct: Math.round(c.lf * 100),
      };
      if (c.quote.bookBy) facts.book_by = c.quote.bookBy;
      if (c.missP != null) facts.miss_prob_pct = Math.round(c.missP * 100);
      if (c.seats) {
        facts.seat_ids = c.seats.seatIds.join(', ');
        facts.car_no = c.seats.car;
        facts.seat_count = c.seats.seatIds.length;
      }
      if (fside) facts.fuji_side = c.quote.seatClass === 'green' && fside === 'E' ? 'D' : fside;
      if (leg.endPlace) facts.dest_name = leg.endPlace.en;
      if (leg.startPlace) facts.home_name = leg.startPlace.en;
      return {
        id: `${t.id}@${leg.date}:${leg.fromId}-${leg.toId}`,
        labels: labels.get(c), train: t, quote: c.quote, seats: c.seats, wake: c.wake, risk: c.risk,
        arriveAtDestMin: c.arriveAtDestMin, missProbability: c.missP,
        scores: c.scores, dominated: c.dominated, facts,
      };
    });
  return { options, rejected };
}

/**
 * @param {TripRequest} request
 * @returns {PlanResult}
 */
export function plan(request) {
  const home = request.homePlaceId ? placeById(request.homePlaceId) : null;
  const dest = request.destPlaceId ? placeById(request.destPlaceId) : null;
  const toId = request.toId ?? dest?.stationId;
  if (!request.fromId || !toId) throw new Error('plan: fromId and toId (or destPlaceId) are required');
  const req = { ...request, toId };
  const out = planLeg(req, {
    fromId: req.fromId, toId, date: req.date, departAfterMin: req.departAfterMin, arriveByMin: req.arriveByMin,
    startPlace: home, endPlace: dest,
  });
  /** @type {PlanResult} */
  const result = { request: req, options: out.options, rejected: out.rejected, outbound: out.options };
  if (req.return) {
    const back = planLeg(req, {
      fromId: toId, toId: req.fromId, date: req.return.date, departAfterMin: req.return.departAfterMin,
      arriveByMin: req.return.arriveByMin, startPlace: dest, endPlace: home,
    });
    result.inbound = back.options;
    result.inboundRejected = back.rejected;
  }
  return result;
}
