import { describe, expect, it } from "vitest";
import type { Incident } from "../../src/ai/incidents.js";
import { clearanceInterval, hourBand, kaplanMeier, kmSurvival, persistenceProbability } from "../../src/ai/survival.js";
import { gaussian, rng } from "../../src/ml/linalg.js";
import type { LineId } from "../../src/types.js";

const DAY = 86_400_000;
const BASE = Date.parse("2026-01-05T01:00:00Z"); // 10:00 JST ("midday")

/** Past incidents: lognormal durations (median 60 min, sigma 0.7), independent exponential censoring. */
function history(r: () => number, n: number, opts: { censorMean?: number; line?: LineId; cause?: Incident["cause"] } = {}): Incident[] {
  const out: Incident[] = [];
  for (let i = 0; i < n; i++) {
    const start = BASE + i * DAY;
    const T = 60 * Math.exp(0.7 * gaussian(r));
    const C = opts.censorMean ? -opts.censorMean * Math.log(1 - r()) : Infinity;
    const censored = C < T;
    const dur = Math.min(T, C);
    out.push({
      id: `inc-${i}`, line: opts.line ?? "yamanote", start: new Date(start).toISOString(),
      end: censored ? null : new Date(start + dur * 60_000).toISOString(), lastSeen: new Date(start + dur * 60_000).toISOString(),
      censored, maxDelayMinutes: null, suspended: false, cause: opts.cause ?? "person_injury", place: null, texts: [],
    });
  }
  return out;
}

/** Marginal coverage of [L, U] for the total duration of a new incident that has lasted `elapsed` minutes. */
function coverage(seeds: number, nPast: number, elapsed: number, censorMean?: number) {
  let hit = 0;
  let total = 0;
  const methods = new Set<string>();
  const widths: number[] = [];
  for (let s = 0; s < seeds; s++) {
    const r = rng(100 + s);
    const past = history(r, nPast, { censorMean });
    const startedAt = new Date(BASE + (nPast + 1) * DAY);
    const iv = clearanceInterval(past, { line: "yamanote", cause: "person_injury", startedAt, now: new Date(startedAt.getTime() + elapsed * 60_000) })!;
    methods.add(iv.method);
    const L = elapsed + iv.lowMin;
    const U = iv.highMin === null ? Infinity : elapsed + iv.highMin;
    widths.push(U - L);
    for (let j = 0; j < 400; ) {
      const T = 60 * Math.exp(0.7 * gaussian(r));
      if (T <= elapsed) continue; // condition on survival to now
      j++;
      total++;
      // Integer-minute rounding of the bounds is outward (floor/ceil), so compare against the real bounds.
      if (T >= L && T <= U) hit++;
    }
  }
  return { coverage: hit / total, methods, medianWidth: widths.sort((a, b) => a - b)[widths.length >> 1]! };
}

describe("conformalized clearance interval", () => {
  it("covers 90% of new clearance times without censoring (split conformal, Bonferroni)", () => {
    const c = coverage(30, 200, 0);
    expect([...c.methods]).toEqual(["conformal"]);
    expect(c.coverage).toBeGreaterThanOrEqual(0.88);
    expect(c.coverage).toBeLessThan(0.95); // not trivially wide (Bonferroni + outward rounding: ~0.905)
  });

  it("keeps coverage with independent right-censoring (KM-weighted upper, censored-time lower)", () => {
    const c = coverage(30, 300, 0, 240);
    // When the largest scores are censored the KM curve can stop above the level: KM fallback then.
    expect(c.methods.has("conformal")).toBe(true);
    expect(c.coverage).toBeGreaterThanOrEqual(0.88);
  });

  it("conditions on the time already elapsed", () => {
    const c = coverage(30, 300, 45);
    expect(c.coverage).toBeGreaterThanOrEqual(0.88);
    expect(c.coverage).toBeLessThan(0.98);
  });

  it("falls back to Kaplan-Meier quantiles for small n, and backs off cells", () => {
    const r = rng(5);
    const past = history(r, 12);
    const startedAt = new Date(BASE + 30 * DAY);
    const iv = clearanceInterval(past, { line: "yamanote", cause: "person_injury", startedAt, now: startedAt })!;
    expect(iv.method).toBe("km");
    expect(iv.n).toBe(12);
    expect(iv.coverage).toBe(0.9);
    // A different cause in the same family: no cause match, so the family cell is used.
    const other = clearanceInterval(past, { line: "keiyo", cause: "signal", startedAt, now: startedAt })!;
    expect(other.cell).toBe("family");
    // No incidents in the family at all: "all".
    const shin = clearanceInterval(past, { line: "tokaido", cause: "signal", startedAt, now: startedAt })!;
    expect(shin.cell).toBe("all");
    expect(clearanceInterval([], { line: "tokaido", cause: "signal", startedAt, now: startedAt })).toBeNull();
  });

  it("never uses the current or later incidents, and reports times from now", () => {
    const r = rng(9);
    const past = history(r, 100);
    const startedAt = new Date(BASE + 50 * DAY); // half the incidents are "in the future"
    const now = new Date(startedAt.getTime() + 10 * 60_000);
    const iv = clearanceInterval(past, { line: "yamanote", cause: "person_injury", startedAt, now })!;
    expect(iv.n).toBeLessThanOrEqual(50);
    expect(Date.parse(iv.lowAt)).toBe(now.getTime() + iv.lowMin * 60_000);
    expect(Date.parse(iv.highAt!)).toBe(now.getTime() + iv.highMin! * 60_000);
  });
});

describe("survival helpers", () => {
  it("KM survival step function and hour bands", () => {
    const km = kaplanMeier([10, 20, 30, 40], [false, false, true, false]);
    expect(kmSurvival(km, 5)).toBe(1);
    expect(kmSurvival(km, 10)).toBeCloseTo(0.75);
    expect(kmSurvival(km, 25)).toBeCloseTo(0.5);
    expect(kmSurvival(km, 40)).toBeCloseTo(0);
    expect(hourBand(Date.parse("2026-01-05T23:00:00Z"))).toBe("morning"); // 08:00 JST
    expect(hourBand(Date.parse("2026-01-05T08:00:00Z"))).toBe("evening"); // 17:00 JST
  });

  it("persistence S(e + dt) / S(e) from the family's incidents", () => {
    const past = history(rng(1), 200);
    const p0 = persistenceProbability(past, "keiyo", 0, 60)!;
    expect(p0).toBeGreaterThan(0.35);
    expect(p0).toBeLessThan(0.65); // median 60 min
    expect(persistenceProbability(past, "keiyo", 30, 0)).toBe(1);
    expect(persistenceProbability(past, "tokaido", 0, 60)).toBeNull(); // no Shinkansen incidents
  });
});
