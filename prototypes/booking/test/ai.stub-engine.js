// Small deterministic stand-in for the engine, used ONLY by the ai.* tests so the AI layer can be
// tested in isolation (the real engine is exercised in ai.integration.test.js). Shapes follow
// CONTRACT.md. Not imported by any app code.

const fmt = (m) => `${String(Math.floor(m / 60) % 24).padStart(2, '0')}:${String(m % 60).padStart(2, '0')}`;
const KM = { tokyo: 0, shinagawa: 6.8, 'shin-yokohama': 28.8, mishima: 120.7, 'shin-fuji': 146.2, nagoya: 366, kyoto: 513.6, 'shin-osaka': 552.6 };
const NAMES = { tokyo: 'Tokyo', shinagawa: 'Shinagawa', 'shin-yokohama': 'Shin-Yokohama', mishima: 'Mishima', 'shin-fuji': 'Shin-Fuji', nagoya: 'Nagoya', kyoto: 'Kyoto', 'shin-osaka': 'Shin-Osaka' };

export function makeStubEngine() {
  const STATIONS = Object.keys(KM).map((id) => ({ id, en: NAMES[id], ja: '', kana: '', km: KM[id] }));
  const PLACES = [{ id: 'shibuya', en: 'Shibuya', ja: '渋谷', kind: 'home', stationId: 'tokyo', minutes: 25 }, { id: 'gion', en: 'Gion', ja: '祇園', kind: 'poi', stationId: 'kyoto', minutes: 22 }];
  const stationById = (id) => {
    const s = STATIONS.find((x) => x.id === id);
    if (!s) throw new Error(`Unknown station id: ${id}`);
    return s;
  };
  // Nozomi every 10 min from 06:00, Hikari at :03 and :33. Tokyo -> Kyoto 135 / 160 min.
  function trainsBetween(date, fromId, toId, { afterMin = 0, beforeMin = 1800 } = {}) {
    const out = [];
    for (let m = 360; m <= 21 * 60 + 30; m += 10) {
      const n = (m - 360) / 10;
      const hikari = n % 3 === 0;
      const dur = hikari ? 160 : 135;
      const t = {
        id: `${hikari ? 'hikari' : 'nozomi'}-${200 + n}`, type: hikari ? 'hikari' : 'nozomi', number: 200 + n, name: `${hikari ? 'Hikari' : 'Nozomi'} ${200 + n}`,
        fromId, toId, depMin: m, arrMin: m + dur, durationMin: dur,
        stops: [{ stationId: fromId, arrMin: null, depMin: m }, { stationId: 'shin-yokohama', arrMin: m + 18, depMin: m + 19 }, { stationId: 'nagoya', arrMin: m + 95, depMin: m + 96 }, { stationId: toId, arrMin: m + dur, depMin: null }],
        consist: 'N700S', cars: 16,
      };
      if (t.depMin >= afterMin && t.depMin <= beforeMin) out.push(t);
    }
    return out;
  }
  const price = (train, seatClass) => (seatClass === 'green' ? 19390 : seatClass === 'nonreserved' ? 13320 : 13970) + (train.type === 'nozomi' ? 0 : -320) + (train.depMin < 420 ? -1000 : 0);
  function bestQuotes({ train, seatClass = 'reserved', passengers = { adults: 1, children: 0 } }) {
    const pax = passengers.adults + passengers.children * 0.5;
    const base = price(train, seatClass);
    return [
      { product: 'smartex', productName: 'smartEX', seatClass, eligible: true, perAdult: base - 200, total: Math.round((base - 200) * pax), breakdown: [] },
      { product: 'standard', productName: 'Standard ticket', seatClass, eligible: true, perAdult: base, total: Math.round(base * pax), breakdown: [] },
      { product: 'ex-hayatoku-21', productName: 'EX Hayatoku 21', seatClass, eligible: false, reason: 'book 21 days ahead', perAdult: base - 2500, total: Math.round((base - 2500) * pax), breakdown: [] },
    ];
  }
  const wakePlan = ({ train, home, prepMin = 35, bufferMin = 10 }) => {
    const first = home ? home.minutes : 20;
    const leaveMin = train.depMin - bufferMin - first;
    return { wakeMin: leaveMin - prepMin, leaveMin, firstMileMin: first, platformByMin: train.depMin - bufferMin };
  };
  const delayRisk = (train) => ({ p10: train.depMin > 1200 ? 0.12 : 0.05, p30: 0.01, expectedMin: 0.6, factors: [] });
  const missProbability = (arrMin, deadline) => (arrMin > deadline ? 1 : arrMin + 10 > deadline ? 0.06 : 0.01);
  const fujiSide = (fromId, toId) => (KM[fromId] <= 120.7 && KM[toId] >= 146.2 ? 'E' : KM[toId] <= 120.7 && KM[fromId] >= 146.2 ? 'A' : null);
  const seatMap = () => [{ no: 7, cls: 'reserved', rows: 20, letters: ['A', 'B', 'C', 'D', 'E'], seats: [] }];
  const recommendSeats = (cars, prefs) => [{ seatIds: [prefs.fuji ? '7-12E' : '7-12A'], score: 1, reasons: prefs.fuji ? ['fuji', 'window'] : ['window'] }];
  function plan(request) {
    const home = request.homePlaceId ? PLACES.find((p) => p.id === request.homePlaceId) : null;
    const dest = request.destPlaceId ? PLACES.find((p) => p.id === request.destPlaceId) : null;
    let trains = trainsBetween(request.date, request.fromId, request.toId, { afterMin: request.departAfterMin ?? 0 });
    const rejected = [];
    if (request.arriveByMin != null) trains = trains.filter((t) => (t.arrMin + (dest?.minutes || 0) <= request.arriveByMin) || (rejected.push({ trainId: t.id, reason: 'late' }), false));
    const seatClass = request.seatClass || 'reserved';
    const opts = trains.slice(0, 6).map((t) => {
      const q = bestQuotes({ train: t, seatClass, passengers: request.passengers })[0];
      const w = wakePlan({ train: t, home });
      return {
        id: `opt-${t.id}`, labels: [], train: t, quote: q, seats: { seatIds: ['7-12E'], score: 1, reasons: ['window'] }, wake: w, risk: delayRisk(t),
        arriveAtDestMin: t.arrMin + (dest?.minutes || 0), scores: {}, dominated: false,
        facts: { train_name: t.name, dep_time: fmt(t.depMin), arr_time: fmt(t.arrMin), price_total: q.total, wake_time: fmt(w.wakeMin), product_name: q.productName, p_late_10: 5 },
      };
    });
    if (opts.length) {
      opts.reduce((a, b) => (b.quote.total < a.quote.total ? b : a)).labels.push('cheapest');
      opts.reduce((a, b) => (b.wake.wakeMin > a.wake.wakeMin ? b : a)).labels.push('most-sleep');
      opts.reduce((a, b) => (b.train.arrMin < a.train.arrMin ? b : a)).labels.push('fastest');
    }
    return { request, options: opts, rejected, outbound: opts };
  }
  function rebookOptions(booking, disruption, nowMin) {
    const req = booking.request;
    const trains = trainsBetween(req.date, req.fromId, req.toId, { afterMin: Math.max(nowMin + 30, booking.option.train.depMin - 30) }).filter((t) => t.id !== booking.option.train.id).slice(0, 4);
    return {
      rule: disruption.cancelled ? 'Cancelled: free change or full refund.' : 'Change before departure is free.',
      options: trains.map((t) => {
        const w = wakePlan({ train: t, home: null });
        return { train: t, wake: w, deltaYen: price(t, req.seatClass || 'reserved') - booking.option.quote.total, deltaSleepMin: w.wakeMin - booking.option.wake.wakeMin, note: '' };
      }),
    };
  }
  return { STATIONS, PLACES, stationById, trainsBetween, trainById: (d, id) => trainsBetween(d, 'tokyo', 'kyoto').find((t) => t.id === id) || null, bestQuotes, wakePlan, delayRisk, missProbability, fujiSide, seatMap, recommendSeats, plan, rebookOptions, fmt };
}

export const BASE_REQUEST = {
  fromId: 'tokyo', toId: 'kyoto', date: '2026-12-19', passengers: { adults: 1, children: 0 }, seatClass: 'reserved',
  prefs: {}, priorities: { price: 0.5, sleep: 0.5, speed: 0.5, comfort: 0.3, reliability: 0.5 }, bookingDate: '2026-12-17', departAfterMin: 420,
};
