import { describe, expect, it } from "vitest";
import { isHoliday, isHolidayDate, isHolidayEve, isPeakTravel } from "../../src/ml/calendar.js";
import { featureIndex, featurize, FEATURE_NAMES, N_FEATURES } from "../../src/ml/features.js";
import { labelFromSlice, sliceFromRows, exceeds, intervalOfLineRow } from "../../src/ml/labels.js";
import { lineStateAt } from "../../src/ml/dataset.js";
import { fromJst } from "../../src/ml/time.js";
import { EMPTY_WEATHER, samplesFromLogged, summarizeWeather } from "../../src/ml/weatherSummary.js";
import { at, lineObs, T0, trainObs, weatherObs } from "../historyFixtures.js";
import type { LineObservation } from "../../src/history/types.js";

describe("calendar", () => {
  it("knows fixed, Monday, equinox, substitute and citizens' holidays", () => {
    expect(isHolidayDate("2026-01-01")).toBe(true);
    expect(isHolidayDate("2026-01-12")).toBe(true); // Coming of Age Day, 2nd Monday
    expect(isHolidayDate("2026-03-20")).toBe(true); // vernal equinox
    expect(isHolidayDate("2026-09-21")).toBe(true); // Respect for the Aged Day
    expect(isHolidayDate("2026-09-22")).toBe(true); // citizens' holiday between two holidays
    expect(isHolidayDate("2026-09-23")).toBe(true); // autumnal equinox
    expect(isHolidayDate("2027-03-22")).toBe(true); // substitute for equinox on Sunday 3/21
    expect(isHolidayDate("2026-05-06")).toBe(true); // substitute: 5/3 is a Sunday
    expect(isHolidayDate("2026-06-15")).toBe(false);
  });
  it("uses the Japan date, not the UTC date", () => {
    expect(isHoliday(new Date("2025-12-31T15:30:00Z"))).toBe(true); // 2026-01-01 00:30 JST
    expect(isHoliday(new Date("2025-12-31T14:30:00Z"))).toBe(false);
  });
  it("flags holiday eves and peak travel", () => {
    expect(isHolidayEve(fromJst(2026, 12, 18, 9))).toBe(true); // Friday
    expect(isHolidayEve(fromJst(2026, 12, 16, 9))).toBe(false);
    expect(isPeakTravel(fromJst(2026, 12, 30, 9))).toBe(true);
    expect(isPeakTravel(fromJst(2026, 8, 13, 9))).toBe(true);
    expect(isPeakTravel(fromJst(2026, 6, 13, 9))).toBe(false);
  });
});

describe("labels", () => {
  const t = T0 + 30 * 60_000;
  it("reads exact classes from line rows and carries state between change rows", () => {
    const s = sliceFromRows({ lines: [lineObs(0, "sanyo", "normal"), lineObs(32, "sanyo", "delayed", 20)] });
    expect(labelFromSlice(s, "sanyo", t)).toEqual({ lo: 2, hi: 2 });
    expect(labelFromSlice(s, "sanyo", T0 + 1 * 60_000)).toBeNull(); // no row before the window start
    expect(labelFromSlice(sliceFromRows({ lines: [lineObs(0, "sanyo", "normal"), lineObs(45, "sanyo", "delayed", 20)] }), "sanyo", T0 + 6 * 60_000)).toEqual({ lo: 0, hi: 0 });
  });
  it("censors JR East normal as < 30 and delayed without minutes as 30+", () => {
    expect(intervalOfLineRow({ kind: "normal", delayMinutes: null, source: "jreast" })).toEqual({ lo: 0, hi: 2 });
    expect(intervalOfLineRow({ kind: "delayed", delayMinutes: null, source: "jreast" })).toEqual({ lo: 3, hi: 3 });
    expect(intervalOfLineRow({ kind: "delayed", delayMinutes: null, source: "jrwest" })).toEqual({ lo: 1, hi: 3 });
    expect(intervalOfLineRow({ kind: "suspended", delayMinutes: null, source: "jrwest" })).toEqual({ lo: 3, hi: 3 });
    expect(intervalOfLineRow({ kind: "unknown", delayMinutes: null, source: "jrwest" })).toBeNull();
  });
  it("returns null across recorder gaps and unknown states, never 'normal'", () => {
    const gap = sliceFromRows({ lines: [lineObs(-120, "sanyo", "normal"), lineObs(60, "sanyo", "normal")] });
    expect(labelFromSlice(gap, "sanyo", t)).toBeNull();
    const unk = sliceFromRows({ lines: [lineObs(0, "sanyo", "normal"), lineObs(40, "sanyo", "unknown")] });
    expect(labelFromSlice(unk, "sanyo", t)).toBeNull();
    expect(labelFromSlice(sliceFromRows({ lines: [] }), "sanyo", t)).toBeNull();
  });
  it("uses the median per-train delay on JR Central lines", () => {
    const lines = [lineObs(0, "tokaido", "delayed", 6)];
    const trains = [trainObs(28, "tokaido", "1", 12), trainObs(29, "tokaido", "3", 14), trainObs(31, "tokaido", "5", 40), trainObs(32, "tokaido", "7", 2)];
    // median of 12, 14, 40, 2 = 13 -> class 1
    expect(labelFromSlice(sliceFromRows({ lines, trains }), "tokaido", t)).toEqual({ lo: 1, hi: 1 });
  });
  it("exceeds() is censoring-aware", () => {
    expect(exceeds({ lo: 0, hi: 2 }, 3)).toBe(0);
    expect(exceeds({ lo: 0, hi: 2 }, 1)).toBeNull();
    expect(exceeds({ lo: 3, hi: 3 }, 1)).toBe(1);
  });
});

describe("features", () => {
  const base = { line: "joetsu" as const, weather: EMPTY_WEATHER, typhoonNotice: false };
  it("has a frozen order and one-hot line", () => {
    const x = featurize({ ...base, departureAt: fromJst(2027, 1, 20, 7, 30), asOf: fromJst(2027, 1, 20, 6), state: null });
    expect(x).toHaveLength(N_FEATURES);
    expect(new Set(FEATURE_NAMES).size).toBe(FEATURE_NAMES.length);
    expect(x[featureIndex("line_joetsu")]).toBe(1);
    expect(x[featureIndex("line_tokaido")]).toBe(0);
    expect(x[featureIndex("peak_morning")]).toBe(1);
    expect(x[featureIndex("winter_snow_belt")]).toBe(1);
  });
  it("zeroes the current state for night-before horizons", () => {
    const state = { kind: "delayed" as const, delayMinutes: 40, minutesSinceNonNormal: 0, nonNormalCount7d: 2, coupledDisrupted: true };
    const now = featurize({ ...base, departureAt: fromJst(2027, 1, 20, 7, 30), asOf: fromJst(2027, 1, 20, 7), state });
    const night = featurize({ ...base, departureAt: fromJst(2027, 1, 20, 7, 30), asOf: fromJst(2027, 1, 19, 21), state });
    expect(now[featureIndex("state_delayed")]).toBe(1);
    expect(now[featureIndex("state_coupled")]).toBe(1);
    expect(night[featureIndex("state_delayed")]).toBe(0);
    expect(night[featureIndex("state_delay_x_h")]).toBe(0);
  });
  it("derives weather categories from logged step rows", () => {
    const rows = [weatherObs(0, "niigata", ["joetsu"]), { ...weatherObs(15, "niigata", ["joetsu"]), snowfallCm: 1.5, windGustsKmh: 100, precipitationMm: 6 }];
    const s = summarizeWeather(samplesFromLogged(rows), T0 + 60 * 60_000, new Set(["niigata"]));
    expect(s.snowRateMaxCmH).toBeCloseTo(6);
    expect(s.gustMaxMs).toBeCloseTo(100 / 3.6);
    expect(s.precipMaxMmH).toBeCloseTo(24);
    expect(s.stormRainPoints).toBe(1);
    const x = featurize({ ...base, departureAt: new Date(T0 + 60 * 60_000), asOf: new Date(T0), state: null, weather: s });
    expect(x[featureIndex("heavy_snow")]).toBe(1);
    expect(x[featureIndex("storm_wind")]).toBe(1);
    expect(x[featureIndex("heavy_rain")]).toBe(1);
  });
  it("computes line state with episodes and coupled lines", () => {
    const rows: LineObservation[] = [lineObs(-300, "tohoku", "delayed", 40), lineObs(-240, "tohoku", "normal"), lineObs(-60, "tohoku", "suspended"), lineObs(-20, "tohoku", "normal"), lineObs(-10, "hokkaido", "normal")];
    const st = lineStateAt(sliceFromRows({ lines: [...rows, lineObs(-5, "yamagata", "delayed", 30)] }), "tohoku", T0);
    expect(st?.kind).toBe("normal");
    expect(st?.nonNormalCount7d).toBe(2);
    expect(st?.minutesSinceNonNormal).toBe(20);
    expect(st?.coupledDisrupted).toBe(true);
    expect(at(0)).toBe(new Date(T0).toISOString());
  });
});
