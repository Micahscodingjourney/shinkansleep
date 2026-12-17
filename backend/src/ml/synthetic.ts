import type { LineObservation, NoticeObservation, TrainObservation, WeatherObservation } from "../history/types.js";
import { STATIONS } from "../ai/places.js";
import { SHINKANSEN_LINES as LINES, type ShinkansenLineId as LineId, type LineStatusKind } from "../types.js";
import { WEATHER_LOCATIONS } from "../weather/openMeteo.js";
import { isPeakTravel } from "./calendar.js";
import { gaussian, rng, sigmoid } from "./linalg.js";
import type { OrdinalParams, OrdinalRow } from "./ordinal.js";
import { CENSORED_LINES, routePoints, SNOW_BELT, TRAIN_DATA_LINES } from "./routePoints.js";
import { DAY_MS, HOUR_MS, jst, MIN_MS } from "./time.js";
import type { OrdinalClass } from "./types.js";

/* ------------------------------------------------------------------------------------------------ *
 * 1. Feature-level sampler with known coefficients (for parameter-recovery and calibration tests).   *
 * ------------------------------------------------------------------------------------------------ */

export interface OrdinalSample {
  rows: OrdinalRow[];
  truth: OrdinalParams;
}

/**
 * Draws x ~ mixed binary/gaussian features and Y from the ordinal model with `truth`. Lines listed in
 * `censoredLines` only reveal whether Y = 3 (label [0, 2] otherwise), like JR East data.
 */
export function sampleOrdinalDataset(opts: { n: number; truth: OrdinalParams; nLines: number; seed?: number; censoredLines?: number[] }): OrdinalSample {
  const r = rng(opts.seed ?? 1);
  const p = opts.truth.w.length;
  const cens = new Set(opts.censoredLines ?? []);
  const rows: OrdinalRow[] = [];
  for (let i = 0; i < opts.n; i++) {
    const x = new Float64Array(p);
    for (let j = 0; j < p; j++) x[j] = j % 2 === 0 ? (r() < 0.3 ? 1 : 0) : gaussian(r);
    const lineIdx = Math.floor(r() * opts.nLines);
    let eta = 0;
    for (let j = 0; j < p; j++) eta += opts.truth.w[j]! * x[j]!;
    const d = opts.truth.d;
    const t1 = opts.truth.a[0] + d[lineIdx * 3]!;
    const t2 = t1 + Math.exp(opts.truth.a[1] + d[lineIdx * 3 + 1]!);
    const t3 = t2 + Math.exp(opts.truth.a[2] + d[lineIdx * 3 + 2]!);
    const u = r();
    const p1 = sigmoid(eta - t1);
    const p2 = sigmoid(eta - t2);
    const p3 = sigmoid(eta - t3);
    const y: OrdinalClass = u < p3 ? 3 : u < p2 ? 2 : u < p1 ? 1 : 0;
    const label = cens.has(lineIdx) ? (y === 3 ? { lo: 3, hi: 3 } : { lo: 0, hi: 2 }) : { lo: y, hi: y };
    rows.push({ x, lineIdx, label: label as OrdinalRow["label"] });
  }
  return { rows, truth: opts.truth };
}

/* ------------------------------------------------------------------------------------------------ *
 * 2. Synthetic history: weather, incidents, recorder behaviour, operator texts.                      *
 * ------------------------------------------------------------------------------------------------ */

export type SyntheticCause = "signal" | "power" | "rolling_stock" | "track" | "snow" | "wind" | "rain" | "earthquake" | "person_injury" | "animal" | "obstacle" | "inspection";

export interface SyntheticIncident {
  id: string;
  line: LineId;
  start: number;
  end: number;
  cause: SyntheticCause;
  place: string;
  /** Scenario key: same (line, cause, place) incidents are "relevant" to each other in retrieval evals. */
  scenario: string;
  maxDelay: number;
  suspended: boolean;
}

export interface SyntheticHistory {
  lines: LineObservation[];
  trains: TrainObservation[];
  weather: WeatherObservation[];
  notices: NoticeObservation[];
  incidents: SyntheticIncident[];
}

export interface SyntheticOptions {
  from: Date;
  to: Date;
  seed?: number;
  lines?: readonly LineId[];
  /** Probability per hour that the recorder goes down (Render free sleeps), for 1-3 hours. Default 0.004. */
  gapRate?: number;
  /** Scale on the incident hazard (default 1). */
  hazardScale?: number;
  /** Emit per-train rows for JR Central lines (default true). */
  trains?: boolean;
}

/** True hazard multipliers of the simulator (deliberately different from prior.ts, so learning can help). */
export const TRUE_MULTIPLIERS = { heavyRain: 6, heavySnow: 10, stormWind: 8, strongWind: 2, typhoon: 40, morningPeak: 1.6, peakTravel: 1.5, cold: 1.5 };
/** Base incident starts per day per line. */
const BASE_RATE: Record<LineId, number> = {
  tokaido: 0.25, sanyo: 0.25, kyushu: 0.2, tohoku: 0.25, yamagata: 0.5, akita: 0.5, joetsu: 0.2, hokuriku: 0.25, hokkaido: 0.2, nishiKyushu: 0.15,
};
const SOURCE: Record<LineId, string> = {
  tokaido: "jrcentral", sanyo: "jrwest", kyushu: "jrkyushu", nishiKyushu: "jrkyushu", hokuriku: "jrwest",
  tohoku: "jreast", yamagata: "jreast", akita: "jreast", joetsu: "jreast", hokkaido: "jrhokkaido",
};

interface WeatherEvent {
  kind: "rain" | "snow" | "wind" | "typhoon";
  start: number;
  end: number;
  peak: number;
  locations: Set<string>;
}

const CAUSE_TEXT: Record<SyntheticCause, { ja: string[]; en: string[]; durMedian: number; suspend: number }> = {
  signal: { ja: ["{p}駅付近で信号トラブルが発生したため、一部の列車に遅れが出ています。", "{p}駅構内の信号設備の故障のため、列車に遅れが出ています。"], en: ["Due to a signal problem near {p}, some trains are delayed.", "A signal equipment failure at {p} is delaying trains."], durMedian: 50, suspend: 0.15 },
  power: { ja: ["{p}駅付近の停電の影響で、運転を見合わせています。", "{p}駅付近で架線トラブルが発生したため、列車に遅れが出ています。"], en: ["Due to a power outage near {p}, service is suspended.", "Overhead wire trouble near {p} is delaying trains."], durMedian: 80, suspend: 0.5 },
  rolling_stock: { ja: ["{p}駅で車両故障が発生したため、一部の列車に遅れが出ています。"], en: ["Due to a vehicle malfunction at {p}, some trains are delayed."], durMedian: 40, suspend: 0.1 },
  track: { ja: ["{p}駅付近でレールの不具合が見つかったため、列車に遅れが出ています。"], en: ["A rail defect near {p} is delaying trains."], durMedian: 90, suspend: 0.3 },
  snow: { ja: ["{p}付近の大雪の影響で、列車に遅れが出ています。", "降雪のため、{p}駅付近で速度を落として運転しています。"], en: ["Due to heavy snow near {p}, trains are delayed.", "Trains are running at reduced speed near {p} because of snow."], durMedian: 150, suspend: 0.25 },
  wind: { ja: ["強風の影響で、{p}駅付近で運転を見合わせています。", "{p}付近の強風のため、速度を落として運転しています。"], en: ["Due to strong winds near {p}, service is suspended.", "Trains are slowing down near {p} because of strong winds."], durMedian: 100, suspend: 0.45 },
  rain: { ja: ["大雨の影響で、{p}駅付近で運転を見合わせています。", "{p}付近の大雨のため、列車に遅れが出ています。"], en: ["Due to heavy rain near {p}, service is suspended.", "Heavy rain near {p} is delaying trains."], durMedian: 120, suspend: 0.5 },
  earthquake: { ja: ["地震の影響で、{p}駅付近で線路の点検を行っているため運転を見合わせています。"], en: ["Due to an earthquake, service is suspended while tracks near {p} are checked."], durMedian: 60, suspend: 0.8 },
  person_injury: { ja: ["{p}駅で人身事故が発生したため、運転を見合わせています。"], en: ["Due to a passenger injury accident at {p}, service is suspended."], durMedian: 70, suspend: 0.7 },
  animal: { ja: ["{p}駅付近で列車が動物と衝突したため、列車に遅れが出ています。", "{p}駅付近で鹿と衝突した影響で、遅れが出ています。"], en: ["A train hit an animal near {p}; trains are delayed.", "Due to a collision with a deer near {p}, trains are delayed."], durMedian: 45, suspend: 0.2 },
  obstacle: { ja: ["{p}駅付近で倒木があったため、運転を見合わせています。", "{p}駅付近の架線に飛来物が付着したため、列車に遅れが出ています。"], en: ["A fallen tree near {p} has suspended service.", "A foreign object on the overhead wire near {p} is delaying trains."], durMedian: 75, suspend: 0.5 },
  inspection: { ja: ["{p}駅付近で線路内の点検を行っているため、列車に遅れが出ています。"], en: ["Trains are delayed while staff inspect the track near {p}."], durMedian: 35, suspend: 0.1 },
};
const TECH_CAUSES: SyntheticCause[] = ["signal", "power", "rolling_stock", "track", "person_injury", "animal", "obstacle", "inspection", "earthquake"];
const TECH_WEIGHTS = [0.22, 0.1, 0.18, 0.06, 0.14, 0.12, 0.08, 0.08, 0.02];

function pickWeighted<T>(r: () => number, items: readonly T[], weights: readonly number[]): T {
  const total = weights.reduce((s, w) => s + w, 0);
  let u = r() * total;
  for (let i = 0; i < items.length; i++) {
    u -= weights[i]!;
    if (u <= 0) return items[i]!;
  }
  return items[items.length - 1]!;
}

/** Climate (rough): winter cold and snowy in the north, typhoons Aug-Oct in the south/west, rainy season June-July. */
function climate(loc: string, month: number) {
  const north = ["sendai", "morioka", "yamagata", "akita", "niigata", "nagano", "kanazawa", "hakodate", "sapporo"].includes(loc);
  const winter = month === 12 || month <= 2;
  const baseTemp = [5, 6, 9, 14, 19, 22, 26, 27, 24, 18, 12, 7][month - 1]! - (north ? 6 : 0);
  return { baseTemp, snowy: north && winter, rainy: month === 6 || month === 7, typhoon: month >= 8 && month <= 10 && !north };
}

export function generateSyntheticHistory(opts: SyntheticOptions): SyntheticHistory {
  const r = rng(opts.seed ?? 42);
  const lines = opts.lines ?? LINES;
  const from = opts.from.getTime();
  const to = opts.to.getTime();
  const STEP = 5 * MIN_MS;
  const hazardScale = opts.hazardScale ?? 1;
  const gapRate = opts.gapRate ?? 0.004;

  // Recorder downtime (shared by all tables).
  const down: [number, number][] = [];
  for (let h = from; h < to; h += HOUR_MS) if (r() < gapRate) down.push([h, h + (1 + Math.floor(r() * 3)) * HOUR_MS]);
  const isDown = (t: number) => down.some(([a, b]) => t >= a && t < b);

  // Weather events.
  const locs = WEATHER_LOCATIONS;
  const events: WeatherEvent[] = [];
  for (let day = from; day < to; day += DAY_MS) {
    const month = jst(day).month;
    for (const l of locs) {
      const c = climate(l.key, month);
      // Region-wide events start at a seed location and cover its neighbours on the same lines.
      const neighbours = new Set(locs.filter((o) => o.lines.some((x) => l.lines.includes(x)) && Math.abs(o.latitude - l.latitude) < 1.5).map((o) => o.key));
      const start = day + r() * DAY_MS;
      if (c.snowy && r() < 0.06) events.push({ kind: "snow", start, end: start + (6 + r() * 18) * HOUR_MS, peak: 2 + r() * 4, locations: neighbours });
      if (r() < (c.rainy ? 0.05 : 0.012)) events.push({ kind: "rain", start, end: start + (2 + r() * 8) * HOUR_MS, peak: 15 + r() * 30, locations: neighbours });
      if (r() < 0.012) events.push({ kind: "wind", start, end: start + (3 + r() * 9) * HOUR_MS, peak: 70 + r() * 50, locations: neighbours });
      if (c.typhoon && r() < 0.004) events.push({ kind: "typhoon", start, end: start + (12 + r() * 18) * HOUR_MS, peak: 1, locations: neighbours });
    }
  }
  const weatherAt = (loc: string, t: number) => {
    const p = jst(t);
    const c = climate(loc, p.month);
    let temp = c.baseTemp + 4 * Math.sin(((p.hourFloat - 9) / 24) * 2 * Math.PI) + Math.sin(t / 3.1e8) * 3;
    let precip = 0;
    let snow = 0;
    let gust = 15 + 10 * Math.abs(Math.sin(t / 1.7e7));
    for (const e of events) {
      if (t < e.start || t >= e.end || !e.locations.has(loc)) continue;
      const phase = Math.sin(((t - e.start) / (e.end - e.start)) * Math.PI);
      if (e.kind === "rain") precip = Math.max(precip, e.peak * phase);
      if (e.kind === "snow") {
        snow = Math.max(snow, e.peak * phase);
        temp = Math.min(temp, -2 - 6 * phase);
      }
      if (e.kind === "wind") gust = Math.max(gust, e.peak * phase);
      if (e.kind === "typhoon") {
        precip = Math.max(precip, 35 * phase);
        gust = Math.max(gust, 110 * phase);
      }
    }
    return { temp, precip, snow, gust };
  };

  const weather: WeatherObservation[] = [];
  const lastW = new Map<string, string>();
  for (let t = from; t < to; t += 15 * MIN_MS) {
    if (isDown(t)) continue;
    for (const l of locs) {
      const w = weatherAt(l.key, t);
      const row: WeatherObservation = {
        observedAt: new Date(t).toISOString(), location: l.key, latitude: l.latitude, longitude: l.longitude, lines: [...l.lines],
        weatherTime: new Date(t).toISOString(), temperatureC: Math.round(w.temp * 10) / 10,
        precipitationMm: Math.round((w.precip / 4) * 10) / 10, snowfallCm: Math.round((w.snow / 4) * 10) / 10,
        windSpeedKmh: Math.round(w.gust * 0.6), windGustsKmh: Math.round(w.gust), weatherCode: w.snow > 0 ? 73 : w.precip > 0 ? 63 : 1,
        missing: false, reason: "change",
      };
      const key = `${row.temperatureC}|${row.precipitationMm}|${row.snowfallCm}|${row.windGustsKmh}`;
      if (lastW.get(l.key) === key) continue;
      lastW.set(l.key, key);
      weather.push(row);
    }
  }

  // Incidents.
  const incidents: SyntheticIncident[] = [];
  let seq = 0;
  for (const line of lines) {
    const points = routePoints(line).map((p) => p.key);
    const stations = STATIONS[line]!;
    let busyUntil = 0;
    for (let t = from; t < to; t += STEP) {
      if (t < busyUntil) continue;
      const p = jst(t);
      let mult = 1;
      let weatherCause: SyntheticCause | null = null;
      let typhoon = false;
      for (const loc of points) {
        const w = weatherAt(loc, t);
        if (w.precip >= 20) { mult *= TRUE_MULTIPLIERS.heavyRain; weatherCause = "rain"; }
        if (w.snow >= 3 && SNOW_BELT.has(line)) { mult *= TRUE_MULTIPLIERS.heavySnow; weatherCause = "snow"; }
        else if (w.snow >= 3) { mult *= 3; weatherCause = "snow"; }
        if (w.gust / 3.6 >= 25) { mult *= TRUE_MULTIPLIERS.stormWind; weatherCause = "wind"; }
        else if (w.gust / 3.6 >= 20) { mult *= TRUE_MULTIPLIERS.strongWind; weatherCause ??= "wind"; }
        if (w.temp <= -10) mult *= TRUE_MULTIPLIERS.cold;
        if (w.precip >= 20 && w.gust / 3.6 >= 25) typhoon = true;
        if (mult > 1) break; // one point is enough for the multiplier
      }
      if (typhoon) mult *= TRUE_MULTIPLIERS.typhoon / (TRUE_MULTIPLIERS.heavyRain * TRUE_MULTIPLIERS.stormWind);
      if (p.hourFloat >= 7 && p.hourFloat < 9) mult *= TRUE_MULTIPLIERS.morningPeak;
      if (isPeakTravel(t)) mult *= TRUE_MULTIPLIERS.peakTravel;
      if (p.hourFloat < 6 || p.hourFloat >= 23.5) mult *= 0.2; // no service at night
      const perStep = (BASE_RATE[line] * hazardScale * mult * STEP) / DAY_MS;
      if (r() >= Math.min(0.5, perStep)) continue;
      const cause = weatherCause && r() < 0.85 ? weatherCause : pickWeighted(r, TECH_CAUSES, TECH_WEIGHTS);
      const spec = CAUSE_TEXT[cause];
      const [place] = stations[Math.floor(r() * stations.length)]!;
      const dur = Math.max(15, spec.durMedian * Math.exp(0.6 * gaussian(r)));
      const suspended = r() < spec.suspend;
      const maxDelay = suspended ? Math.round(dur * 0.8 + 20) : Math.round(Math.max(5, 14 * Math.exp(0.8 * gaussian(r))) * (weatherCause ? 1.6 : 1));
      const start = t;
      const end = Math.min(to, start + dur * MIN_MS);
      busyUntil = end + 20 * MIN_MS;
      incidents.push({ id: `syn-${line}-${++seq}`, line, start, end, cause, place, scenario: `${line}|${cause}|${place}`, maxDelay, suspended });
    }
  }

  // Line observations as the recorder writes them (change or hourly heartbeat), with source semantics.
  const lineRows: LineObservation[] = [];
  const notices: NoticeObservation[] = [];
  const trains: TrainObservation[] = [];
  const byLine = new Map<LineId, SyntheticIncident[]>();
  for (const inc of incidents) byLine.set(inc.line, [...(byLine.get(inc.line) ?? []), inc]);
  for (const line of lines) {
    const incs = byLine.get(line) ?? [];
    const source = SOURCE[line];
    let last: { key: string; at: number } | null = null;
    const seenText = new Set<string>();
    let k = 0;
    // Train runs (JR Central data lines): a handful of representative runs at a time.
    const runs: { number: string; dir: "up" | "down"; until: number; delay: number; lastKey: string; lastAt: number }[] = [];
    let trainSeq = 1;
    for (let t = from; t < to; t += STEP) {
      while (k < incs.length && incs[k]!.end + 20 * MIN_MS < t) k++;
      const inc = incs[k] && incs[k]!.start <= t && t < incs[k]!.end ? incs[k]! : null;
      const p = jst(t);
      let kind: LineStatusKind = "normal";
      let delay: number | null = null;
      let message: string | null = null;
      if (inc) {
        const frac = (t - inc.start) / (inc.end - inc.start);
        const cur = Math.round(inc.maxDelay * Math.min(1, 0.4 + frac));
        const spec = CAUSE_TEXT[inc.cause];
        const variant = Number(inc.id.split("-").pop()) % spec.ja.length;
        const typhoonText = events.some((e) => e.kind === "typhoon" && t >= e.start && t < e.end && routePoints(line).some((pt) => e.locations.has(pt.key)));
        const ja = spec.ja[variant]!.replace("{p}", STATIONS[line]!.find(([en]) => en === inc.place)![1]);
        const en = spec.en[variant]!.replace("{p}", inc.place);
        message = `${typhoonText ? "台風の接近に伴い、" : ""}${ja} ${en}${inc.suspended ? "" : ` (最大${cur}分の遅れ / up to ${cur} min)`}`;
        if (inc.suspended) kind = "suspended";
        else {
          kind = "delayed";
          delay = cur;
        }
        // JR East / JR Hokkaido only report 30+ minute delays.
        if (CENSORED_LINES.has(line) && kind === "delayed" && cur < 30) {
          kind = "normal";
          delay = null;
          message = null;
        }
        // JR West sometimes omits minutes.
        if (source === "jrwest" && kind === "delayed" && inc.maxDelay % 5 === 0) delay = null;
      }
      if (!isDown(t)) {
        const key = `${kind}|${delay}|${message}`;
        const reason = !last || last.key !== key ? "change" : t - last.at >= HOUR_MS ? "heartbeat" : null;
        if (reason) {
          lineRows.push({ observedAt: new Date(t).toISOString(), line, kind, delayMinutes: delay, source, message, fetchedAt: new Date(t).toISOString(), reason });
          last = { key, at: t };
        }
        if (message && !seenText.has(message.replace(/\d+/g, "#"))) {
          seenText.add(message.replace(/\d+/g, "#"));
          notices.push({ observedAt: new Date(t).toISOString(), line, source, kind, delayMinutes: delay, message });
        }
      } else {
        last = null; // after a gap the recorder stores a fresh "change" row
      }
      if (opts.trains === false || !TRAIN_DATA_LINES.has(line)) continue;
      if (p.hourFloat < 6 || p.hourFloat >= 23.5) {
        runs.length = 0;
        continue;
      }
      while (runs.length < 5) runs.push({ number: String(trainSeq++), dir: trainSeq % 2 ? "down" : "up", until: t + (90 + r() * 90) * MIN_MS, delay: 0, lastKey: "", lastAt: 0 });
      for (let i = runs.length - 1; i >= 0; i--) {
        const run = runs[i]!;
        if (t >= run.until) {
          runs.splice(i, 1);
          continue;
        }
        const target = inc ? (inc.suspended ? inc.maxDelay : Math.round(inc.maxDelay * Math.min(1, 0.4 + (t - inc.start) / (inc.end - inc.start)))) : 0;
        run.delay = Math.max(0, Math.round(target + (target ? gaussian(r) * 3 : r() < 0.05 ? 1 : 0)));
        if (isDown(t)) continue;
        const key = String(run.delay);
        if (run.lastKey === key && t - run.lastAt < 30 * MIN_MS) continue;
        trains.push({
          observedAt: new Date(t).toISOString(), serviceDate: p.date, line, operator: "jrcentral", trainType: "6", trainName: "Nozomi",
          trainNumber: run.number, direction: run.dir, delayMinutes: run.delay, stationId: null, stationName: null, position: "between",
          reason: run.lastKey === key ? "heartbeat" : "change",
        });
        run.lastKey = key;
        run.lastAt = t;
      }
    }
  }
  const byTime = <T extends { observedAt: string }>(a: T, b: T) => Date.parse(a.observedAt) - Date.parse(b.observedAt);
  return { lines: lineRows.sort(byTime), trains: trains.sort(byTime), weather: weather.sort(byTime), notices: notices.sort(byTime), incidents };
}
