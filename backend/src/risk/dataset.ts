import type { HistoryReader } from "../ml/types.js";
import { LINES, type LineId } from "../types.js";
import { historyPointKeys } from "./areas.js";
import { features, type TrainingWindow } from "./model.js";
import { LINE_THRESHOLDS } from "./thresholds.js";

/**
 * Training windows from our delay history (docs/WAVE2.md §4): for every line and every 12 h window
 * (starting each 6 h), y = 1 when any stored line row in the window was "suspended" or delayed 30+ min
 * (the same rows the incident builder in ai/incidents.ts groups), and the features from the weather the
 * recorder logged at the line's points during the window (hindsight weather: a "perfect forecast" proxy
 * for the forecasts used when serving). Warnings and quakes are not in the history: their columns are 0
 * here and keep their prior coefficients in the MAP fit.
 *
 * Streams `history.iterate` and keeps only 3 h bins in memory (49 lines x days x 8 bins), so a 120 day
 * fit stays well under Render's 512 MB.
 */
export const BIN_MS = 3 * 3_600_000;
export const WINDOW_BINS = 4;
export const STEP_BINS = 2;

interface WeatherBin {
  gustKmh: number | null;
  rainMmH: number | null;
  snowCmH: number | null;
}

export async function buildRiskWindows(history: Pick<HistoryReader, "iterate">, from: Date, to: Date, lines: readonly LineId[] = LINES): Promise<TrainingWindow[]> {
  const nBins = Math.max(0, Math.floor((to.getTime() - from.getTime()) / BIN_MS));
  const t0 = from.getTime();
  const seen = new Map<LineId, Uint8Array>();
  const bad = new Map<LineId, Uint8Array>();
  for (const l of lines) {
    seen.set(l, new Uint8Array(nBins));
    bad.set(l, new Uint8Array(nBins));
  }
  const weather = new Map<string, WeatherBin[]>();
  const binOf = (iso: string) => {
    const k = Math.floor((Date.parse(iso) - t0) / BIN_MS);
    return k >= 0 && k < nBins ? k : -1;
  };
  for await (const rec of history.iterate({ from, to }, { types: ["line", "weather"] })) {
    if (rec.type === "line") {
      const r = rec.row;
      const k = binOf(r.observedAt);
      const s = seen.get(r.line);
      if (k < 0 || !s) continue;
      s[k] = 1;
      if (r.kind === "suspended" || (r.delayMinutes ?? 0) >= 30) bad.get(r.line)![k] = 1;
    } else if (rec.type === "weather") {
      const r = rec.row;
      if (r.missing) continue;
      const k = binOf(r.observedAt);
      if (k < 0) continue;
      let bins = weather.get(r.location);
      if (!bins) weather.set(r.location, (bins = Array.from({ length: nBins }, () => ({ gustKmh: null, rainMmH: null, snowCmH: null }))));
      const b = bins[k]!;
      const mx = (a: number | null, v: number | null) => (v === null ? a : a === null ? v : Math.max(a, v));
      b.gustKmh = mx(b.gustKmh, r.windGustsKmh);
      // Logged precipitation and snowfall are 15-minute sums: x4 for an hourly rate.
      b.rainMmH = mx(b.rainMmH, r.precipitationMm === null ? null : r.precipitationMm * 4);
      b.snowCmH = mx(b.snowCmH, r.snowfallCm === null ? null : r.snowfallCm * 4);
    }
  }
  const out: TrainingWindow[] = [];
  for (const line of lines) {
    const s = seen.get(line)!;
    const y = bad.get(line)!;
    const keys = historyPointKeys(line).filter((k) => weather.has(k));
    for (let k = 0; k + WINDOW_BINS <= nBins; k += STEP_BINS) {
      let covered = true;
      let label: 0 | 1 = 0;
      for (let j = k; j < k + WINDOW_BINS; j++) {
        if (!s[j]) covered = false;
        if (y[j]) label = 1;
      }
      if (!covered) continue;
      let gust: number | null = null;
      let rain: number | null = null;
      let snow: number | null = null;
      for (const key of keys) {
        const bins = weather.get(key)!;
        for (let j = k; j < k + WINDOW_BINS; j++) {
          const b = bins[j]!;
          if (b.gustKmh !== null) gust = Math.max(gust ?? 0, b.gustKmh / 3.6);
          if (b.rainMmH !== null) rain = Math.max(rain ?? 0, b.rainMmH);
          if (b.snowCmH !== null) snow = Math.max(snow ?? 0, b.snowCmH);
        }
      }
      out.push({ t: t0 + k * BIN_MS, x: features({ gustMs: gust, rainMmH: rain, snowCmH: snow, warningLevel: 0, quake: false }, LINE_THRESHOLDS[line]), y: label });
    }
  }
  return out;
}
