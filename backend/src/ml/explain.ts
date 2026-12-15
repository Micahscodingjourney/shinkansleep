import { FEATURE_NAMES } from "./features.js";
import type { ForecastDriver } from "./types.js";

/** Sentences for forecast drivers. Keys are feature names; `up`/`down` pick the wording. */
const TEXT: Record<string, { up: [string, string]; down?: [string, string] }> = {
  heavy_rain: { up: ["Heavy rain is forecast along the line.", "沿線で大雨の予報です。"] },
  heavy_snow: { up: ["Heavy snow is forecast along the line.", "沿線で大雪の予報です。"] },
  snow_event: { up: ["Snow is forecast along the line.", "沿線で雪の予報です。"] },
  strong_wind: { up: ["Strong winds are forecast along the line.", "沿線で強風の予報です。"] },
  storm_wind: { up: ["Storm-force gusts are forecast along the line.", "沿線で暴風の予報です。"] },
  extreme_cold: { up: ["Extreme cold is forecast along the line.", "沿線で厳しい冷え込みの予報です。"] },
  typhoon_likely: { up: ["A typhoon may affect the line.", "台風の影響が出る可能性があります。"] },
  w_precip: { up: ["Rain is expected along the line.", "沿線で雨が予想されます。"], down: ["Dry weather is expected.", "天気は安定しています。"] },
  w_gust: { up: ["Gusty winds are expected.", "風が強まる見込みです。"] },
  w_snow12h: { up: ["Snow has been accumulating.", "積雪が増えています。"] },
  w_temp_min: { up: ["Below-freezing temperatures are expected.", "氷点下の気温が予想されます。"] },
  winter_snow_belt: { up: ["Winter on a snow-belt line.", "冬の豪雪地帯を走る路線です。"] },
  peak_travel: { up: ["Peak travel season: trains are busy.", "繁忙期で列車が混み合います。"] },
  peak_morning: { up: ["Morning rush hour.", "朝の混雑時間帯です。"] },
  peak_evening: { up: ["Evening rush hour.", "夕方の混雑時間帯です。"] },
  peak_early: { up: ["Early-morning trains.", "早朝の列車です。"] },
  holiday: { up: ["Holiday traffic.", "休日ダイヤです。"] },
  holiday_eve: { up: ["Busy day before a holiday.", "連休前で混雑が予想されます。"] },
  state_delayed: { up: ["The line is delayed right now.", "現在、遅れが出ています。"] },
  state_suspended: { up: ["The line is suspended right now.", "現在、運転を見合わせています。"] },
  state_delay: { up: ["Current delays are large.", "現在の遅れが大きくなっています。"] },
  state_notice: { up: ["The operator has posted a notice.", "運行会社からお知らせが出ています。"] },
  state_recent: { up: ["The line was disrupted recently.", "最近、運行の乱れがありました。"] },
  state_count7d: { up: ["Several disruptions this week.", "今週は運行の乱れが続いています。"] },
  state_coupled: { up: ["A connecting line is delayed.", "直通する路線で遅れが出ています。"] },
  log_horizon: { up: ["The departure is still far off.", "出発までまだ時間があります。"], down: ["Departure is close.", "出発が近づいています。"] },
};

const GENERIC: [string, string] = ["Typical pattern for this time and line.", "この時間帯・路線の一般的な傾向です。"];

/**
 * Top drivers by contribution to the log-odds versus an average day: c_i = w_i * (x_i - xbar_i).
 * Line identity and calendar sin/cos terms are summarized as one generic sentence at most.
 */
export function explain(w: Float64Array, x: Float64Array, xbar: Float64Array, max = 3, minAbs = 0.15): ForecastDriver[] {
  const contrib: { name: string; c: number }[] = [];
  for (let i = 0; i < w.length; i++) {
    const c = w[i]! * (x[i]! - xbar[i]!);
    if (Math.abs(c) >= minAbs) contrib.push({ name: FEATURE_NAMES[i]!, c });
  }
  // Fold interaction terms into their state feature.
  const merged = new Map<string, number>();
  for (const { name, c } of contrib) {
    const base = name.endsWith("_x_h") ? name.slice(0, -4) : name;
    merged.set(base, (merged.get(base) ?? 0) + c);
  }
  const ranked = [...merged.entries()].filter(([, c]) => Math.abs(c) >= minAbs).sort((a, b) => Math.abs(b[1]) - Math.abs(a[1]));
  const out: ForecastDriver[] = [];
  let generic = false;
  for (const [name, c] of ranked) {
    if (out.length >= max) break;
    const direction = c > 0 ? "up" : "down";
    const t = TEXT[name];
    const pair = t ? (direction === "up" ? t.up : t.down) : undefined;
    if (!pair) {
      if (generic || direction === "down") continue;
      generic = true;
      out.push({ feature: name, direction, text: GENERIC[0], textJa: GENERIC[1] });
      continue;
    }
    out.push({ feature: name, direction, text: pair[0], textJa: pair[1] });
  }
  return out;
}
