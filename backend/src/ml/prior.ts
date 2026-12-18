import { SHINKANSEN_LINES as LINES, type ShinkansenLineId as LineId } from "../types.js";
import { FEATURE_NAMES, featureIndex, N_FEATURES } from "./features.js";
import { N_LINES } from "./dataset.js";
import type { OrdinalParams, OrdinalPrior } from "./ordinal.js";

/**
 * Heuristic prior model: a hand-written log-odds model, reviewed by a human, in exactly the ordinal
 * model's parametrization. It is both the cold-start predictor (`source: "prior"`) and the Bayesian prior
 * mean the trained model is shrunk towards.
 *
 * Owner approved 2026-12-18: the numbers below are judgement calls, not fitted values. Each has a comment.
 */

/**
 * Reference line (Tōkaidō) base rates for an ordinary day: P(>=10), P(>=15), P(>=30 or suspended).
 * Source of judgement: JR Central's published average delay is well under a minute per train; days with
 * 10+ minute delays on a given 30-min window are rare outside weather and incidents.
 */
export const REFERENCE_RATES = [0.04, 0.025, 0.01] as const;

/** Line base rate of P(>=30 or suspended) on an ordinary day, relative to Tōkaidō (judgement per line). */
export const LINE_P30: Record<LineId, number> = {
  tokaido: 0.01, // dedicated track, ATC, frequent service; reference
  sanyo: 0.012, // long route, through-running with Tōkaidō and Kyūshū
  kyushu: 0.012, // heavy rain season (June-July) and typhoons
  tohoku: 0.012, // long route; snow handled well (sprinklers) but wind on the Sendai plain
  yamagata: 0.03, // mini-shinkansen on conventional track: level crossings, animals, snow
  akita: 0.03, // mini-shinkansen on conventional track: animals, snow, wind in the Ōu mountains
  joetsu: 0.012, // snow sprinklers; winter effect added via winter_snow_belt
  hokuriku: 0.015, // heavy snow near Kanazawa/Toyama, wind
  hokkaido: 0.015, // Seikan tunnel section speed limits, snow
  nishiKyushu: 0.012, // short isolated line; rain
};

const logOdds = (p: number) => Math.log(p / (1 - p));

/** Odds multipliers (natural log of the factor). Paired features multiply, e.g. strong x storm = x10. */
export const PRIOR_LOG_ODDS: Record<string, number> = {
  peak_morning: Math.log(1.2), // crowding, longer dwell times
  peak_evening: Math.log(1.15),
  peak_travel: Math.log(1.3), // New Year, Golden Week, Obon: full trains, longer dwell
  winter_snow_belt: Math.log(2), // Dec-Feb on snow-belt lines (joetsu Jan-Feb P(>=15) about 0.06)
  heavy_rain: Math.log(4), // rain gauges trigger speed limits / stops at set thresholds
  snow_event: Math.log(1.5),
  heavy_snow: Math.log(4), // with snow_event: x6
  strong_wind: Math.log(2.5),
  storm_wind: Math.log(4), // with strong_wind: x10 (anemometer stops at about 25-30 m/s)
  extreme_cold: Math.log(2), // point freezing, snow compaction
  // Planned suspensions are announced ahead for typhoons. typhoon_likely usually fires together with
  // heavy_rain and storm_wind (x40), so its own factor is small: x2.5 on top gives about x100 in total.
  typhoon_likely: Math.log(2.5),
  // Current state (nowcast). A line delayed now is x30 more likely to be delayed in the next 30-60 min;
  // the _x_h interactions decay this to nothing by STATE_HORIZON_H (log1p(6) = 1.95).
  state_delayed: Math.log(30),
  state_delayed_x_h: -Math.log(30) / Math.log1p(6),
  state_suspended: Math.log(60),
  state_suspended_x_h: -Math.log(60) / Math.log1p(6),
  state_delay: 1.0, // per 30 min of current delay
  state_delay_x_h: -1.0 / Math.log1p(6),
  state_notice: Math.log(1.5),
  state_recent: Math.log(2), // recovering from a disruption
  state_count7d: 0.2,
  state_coupled: Math.log(3), // through trains from a delayed coupled line
  state_coupled_x_h: -Math.log(3) / Math.log1p(6),
};

/** Prior weights in the ordinal parametrization: w (feature log-odds) and theta = a (thresholds). */
export function priorWeights(): { w: Float64Array; theta: number[] } {
  const w = new Float64Array(N_FEATURES);
  for (const line of LINES) w[featureIndex(`line_${line}`)] = logOdds(LINE_P30[line]) - logOdds(LINE_P30.tokaido);
  for (const [name, v] of Object.entries(PRIOR_LOG_ODDS)) w[featureIndex(name)] = v;
  const [p10, p15, p30] = REFERENCE_RATES;
  const t1 = -logOdds(p10);
  const t2 = -logOdds(p15);
  const t3 = -logOdds(p30);
  return { w, theta: [t1, Math.log(t2 - t1), Math.log(t3 - t2)] };
}

export function priorParams(): OrdinalParams {
  const { w, theta } = priorWeights();
  return { w, a: [theta[0]!, theta[1]!, theta[2]!], d: new Float64Array(N_LINES * 3) };
}

/** Bayesian prior for the MAP fit: N(prior weights, sigma^2), thresholds N(prior, 1), line deltas N(0, 0.5^2). */
export function ordinalPrior(sigma: number): OrdinalPrior {
  const { w, theta } = priorWeights();
  return { w, a: [theta[0]!, theta[1]!, theta[2]!], sigma, s: 1, tau: 0.5 };
}

/** "Average day" feature values for explanations when no training means exist. */
export function priorFeatureMeans(): Float64Array {
  const m = new Float64Array(N_FEATURES);
  FEATURE_NAMES.forEach((n, i) => {
    if (n.startsWith("line_")) m[i] = 1 / N_LINES;
    else if (n.startsWith("dow_")) m[i] = 1 / 7;
  });
  return m;
}
