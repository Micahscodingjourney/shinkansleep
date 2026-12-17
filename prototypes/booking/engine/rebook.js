/**
 * Disruption handling: what can you do when your booked train is late or cancelled?
 *
 * Published rules encoded (JR Central / JR West passenger rules, https://railway.jr-central.co.jp/ticket-rule/
 * and the EX rules https://smart-ex.jp/product/hayatoku21/ ):
 * - Arrival delay of 2 hours or more: the limited express fee (特急料金) is refunded in full; the base
 *   fare is not. Applies to all products ("the per-section amount is refunded" for EX早特21).
 * - Cancelled train (運休): full refund with no fee, or change to another train the same/next day at
 *   no charge (same class; JR does not charge a fare difference for the disruption swap).
 * - Before departure, ticketless smartEX/EX tickets change for free any number of times; the standard
 *   ticket once; EX早特21 and Platt Kodama cannot be changed (cancel with fee and rebook).
 * - When the train is just late (< 2h), Shinkansleep's answer is usually "keep it and sleep longer".
 */
import { trainsBetween } from './timetable.js';
import { quote, baseFare, fareKm } from './fares.js';
import { wakePlan } from './sleep.js';
import { placeById } from './places.js';
import { fmt } from './time.js';

/**
 * @typedef {{ option: import('./planner.js').Option, request: import('./planner.js').TripRequest }} Booking
 * @typedef {{ delayMin: number, cancelled?: boolean, lineWide?: boolean }} Disruption
 * lineWide (additive, default true for delays): the whole line is held, so trains scheduled before the
 * delayed one cannot leave earlier than it (typical Tokaido behaviour: trains queue behind the hold).
 * @typedef {{ train: import('./timetable.js').Train, wake: import('./sleep.js').WakePlan, deltaYen: number,
 *   deltaSleepMin: number, note: string, kind: 'keep'|'change'|'refund', meetsArriveBy: boolean,
 *   effectiveDepMin: number, effectiveArrMin: number }} RebookOption
 */

const NO_CHANGE = new Set(['ex-hayatoku-21', 'platt-kodama']);
const EXPRESS_REFUND_AFTER_MIN = 120;

/**
 * @param {Booking} booking
 * @param {Disruption} disruption delayMin = expected delay of the booked train at the boarding station
 * @param {number} nowMin current time (minutes on the travel date)
 * @returns {{ rule: string, expressRefundYen: number, options: RebookOption[] }}
 */
export function rebookOptions(booking, disruption, nowMin) {
  const { option, request } = booking;
  const t = option.train;
  const q = option.quote;
  const date = option.facts?.date ? String(option.facts.date) : request.date;
  const home = request.homePlaceId ? placeById(request.homePlaceId) : null;
  const dest = request.destPlaceId ? placeById(request.destPlaceId) : null;
  const lastMile = dest?.minutes ?? 0;
  const pax = { adults: request.passengers?.adults ?? 1, children: request.passengers?.children ?? 0 };
  const delay = Math.max(0, disruption.delayMin || 0);
  const cancelled = Boolean(disruption.cancelled);
  const orig = wakePlan({ train: t, home, prepMin: request.prepMin, bufferMin: request.bufferMin });
  const fare = baseFare(fareKm(t.fromId, t.toId));
  // Express part of what was paid (paid total minus base fare per head, never below 0).
  const expressPaid = Math.max(0, q.perAdult - fare) * pax.adults + Math.max(0, q.perChild - Math.floor(fare / 20) * 10) * pax.children;
  const expressRefundYen = !cancelled && delay >= EXPRESS_REFUND_AFTER_MIN ? expressPaid : 0;
  const changeable = !NO_CHANGE.has(q.product);

  let rule;
  if (cancelled) rule = 'Train cancelled: full refund with no fee, or move to another train today at no extra charge (same class).';
  else if (delay >= EXPRESS_REFUND_AFTER_MIN) rule = `Delay of ${delay} min (2h+): the limited express fee (${expressRefundYen} yen) is refunded; you can also refund the whole trip without fee if you give up before travelling.`;
  else if (changeable) rule = `${q.productName}: free change before departure${q.product === 'standard' ? ' (once)' : ''}. A ${delay} min delay alone gives no refund.`;
  else rule = `${q.productName} cannot be changed. Keep the train (and sleep in), or cancel with the product's fee and rebook.`;

  /** @type {RebookOption[]} */
  const options = [];
  const meets = (arr) => request.arriveByMin == null || arr + lastMile <= request.arriveByMin;

  if (!cancelled) {
    const effDep = t.depMin + delay;
    const wake = wakePlan({ train: { ...t, depMin: effDep }, home, prepMin: request.prepMin, bufferMin: request.bufferMin });
    options.push({
      kind: 'keep', train: t, wake, deltaYen: expressRefundYen ? -expressRefundYen : 0, deltaSleepMin: wake.wakeMin - orig.wakeMin,
      effectiveDepMin: effDep, effectiveArrMin: t.arrMin + delay, meetsArriveBy: meets(t.arrMin + delay),
      note: delay > 0 ? `Keep ${t.name}: it now leaves ~${fmt(effDep)}, sleep ${wake.wakeMin - orig.wakeMin} min longer.` : `Keep ${t.name}.`,
    });
  }

  if (cancelled || changeable || delay >= EXPRESS_REFUND_AFTER_MIN) {
    // Alternatives around the booked departure: nearest first, later trains preferred on ties.
    const alts = trainsBetween(date, t.fromId, t.toId, { afterMin: Math.max(nowMin, t.depMin - 90), beforeMin: t.depMin + Math.max(180, delay + 60) })
      .filter((x) => x.id !== t.id)
      .sort((a, b) => Math.abs(a.depMin - t.depMin) - Math.abs(b.depMin - t.depMin) || b.depMin - a.depMin);
    const lineWide = !cancelled && delay > 0 && disruption.lineWide !== false;
    for (const alt0 of alts) {
      const altDelay = lineWide ? Math.max(0, Math.min(delay, t.depMin + delay - alt0.depMin)) : 0;
      const alt = altDelay ? { ...alt0, depMin: alt0.depMin + altDelay, arrMin: alt0.arrMin + altDelay } : alt0;
      const wake = wakePlan({ train: alt, home, prepMin: request.prepMin, bufferMin: request.bufferMin });
      if (wake.leaveMin < nowMin) continue; // cannot get to the station in time
      let deltaYen = 0;
      let note;
      if (cancelled) note = `Free move to ${alt.name} (cancellation).`;
      else if (delay >= EXPRESS_REFUND_AFTER_MIN && !changeable) note = `Move to ${alt.name}: with a 2h+ delay the station staff can endorse your ticket for another train.`;
      else {
        const nq = quote({ fromId: t.fromId, toId: t.toId, train: alt, seatClass: q.seatClass, product: q.product, passengers: pax, date, bookingDate: date });
        const sq = nq.eligible ? nq : quote({ fromId: t.fromId, toId: t.toId, train: alt, seatClass: q.seatClass, product: 'smartex', passengers: pax, date, bookingDate: date });
        deltaYen = sq.total - q.total;
        note = `Change to ${alt.name}${sq.product !== q.product ? ` (re-priced as ${sq.productName})` : ''}.`;
      }
      if (altDelay) note += ` Also held ~${altDelay} min by the same disruption.`;
      if (altDelay >= EXPRESS_REFUND_AFTER_MIN && !cancelled) {
        deltaYen -= expressPaid;
        note += ' Express fee refunded (2h+ late).';
      }
      options.push({
        kind: 'change', train: alt0, wake, deltaYen, deltaSleepMin: wake.wakeMin - orig.wakeMin,
        effectiveDepMin: alt.depMin, effectiveArrMin: alt.arrMin, meetsArriveBy: meets(alt.arrMin), note,
      });
      if (options.length >= 8) break;
    }
  }

  // Rank: meets arrive-by first, then least pain = minutes later than the original arrival
  // + half the sleep lost + 1 point per 200 yen extra. The "keep" option is always returned.
  const pain = (/** @type {RebookOption} */ o) => Math.max(0, o.effectiveArrMin - t.arrMin) + 0.5 * Math.max(0, -o.deltaSleepMin) + Math.max(0, o.deltaYen) / 200;
  options.sort((a, b) => Number(b.meetsArriveBy) - Number(a.meetsArriveBy) || pain(a) - pain(b) || b.deltaSleepMin - a.deltaSleepMin);
  const top = options.slice(0, 5);
  const keep = options.find((o) => o.kind === 'keep');
  if (keep && !top.includes(keep)) top[top.length - 1] = keep;
  return { rule, expressRefundYen, options: top };
}
