import { WEATHER_LOCATIONS, type WeatherLocation } from "../weather/openMeteo.js";
import type { ShinkansenLineId as LineId } from "../types.js";

/**
 * Weather reference points per line (3-5 per line where we have them). These are the same points the
 * history recorder logs (WEATHER_LOCATIONS), so training (logged weather) and serving (forecast at the
 * same coordinates) see the same places.
 */
export function routePoints(line: LineId): WeatherLocation[] {
  return WEATHER_LOCATIONS.filter((l) => l.lines.includes(line));
}

/** Coupled lines share infrastructure or through trains: a disruption on one often spills over. */
export const COUPLED: Record<LineId, LineId[]> = {
  tokaido: ["sanyo"],
  sanyo: ["tokaido", "kyushu"],
  kyushu: ["sanyo"],
  tohoku: ["hokkaido", "yamagata", "akita"],
  yamagata: ["tohoku"],
  akita: ["tohoku"],
  hokkaido: ["tohoku"],
  joetsu: ["hokuriku"],
  hokuriku: ["joetsu"],
  nishiKyushu: [],
};

/** Lines whose status source only reports >= 30 min delays (JR East, JR Hokkaido): classes 0-2 are censored. */
export const CENSORED_LINES: ReadonlySet<LineId> = new Set<LineId>(["tohoku", "yamagata", "akita", "joetsu", "hokkaido"]);

/** Sources that only report delays of 30 min or more. */
export const CENSORED_SOURCES: ReadonlySet<string> = new Set(["jreast", "jrhokkaido"]);

/** Lines with JR Central per-train delays (Tōkaidō, plus Sanyō/Kyūshū through trains). */
export const TRAIN_DATA_LINES: ReadonlySet<LineId> = new Set<LineId>(["tokaido", "sanyo", "kyushu"]);

/** Snow-belt lines (winter disruptions are common). */
export const SNOW_BELT: ReadonlySet<LineId> = new Set<LineId>(["tohoku", "yamagata", "akita", "joetsu", "hokuriku", "hokkaido"]);
