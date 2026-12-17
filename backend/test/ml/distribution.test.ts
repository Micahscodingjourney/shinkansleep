import { describe, expect, it } from "vitest";
import type { LineObservation } from "../../src/history/types.js";
import { MemoryHistoryStore } from "../../src/history/store.js";
import { MemoryKeyValueStore } from "../../src/history/kv.js";
import {
  BASE_SHAPE,
  binMask,
  binOf,
  binsFromThresholds,
  conditionOnLive,
  coveredBy,
  fitCensoredMultinomial,
  intervalOfRow,
  lineFamily,
  probAtLeast,
  roundProbabilities,
  roundUpToObservable,
  windowInterval,
  withinClassShares,
} from "../../src/ml/distribution.js";
import { DelayDistributionService } from "../../src/ml/distributionService.js";
import { buildEmpiricalCounts, cellKey, dayType, EmpiricalPrior, WindowStream } from "../../src/ml/empirical.js";
import { rng } from "../../src/ml/linalg.js";
import { jst } from "../../src/ml/time.js";
import type { LineId, LineStatus } from "../../src/types.js";

const T0 = Date.parse("2026-10-05T00:00:00Z"); // a Monday, 09:00 JST
const row = (t: number, line: LineId, kind: LineObservation["kind"], delayMinutes: number | null = null, source = "jreast"): LineObservation => ({
  observedAt: new Date(t).toISOString(), line, kind, delayMinutes, source, message: null, fetchedAt: new Date(t).toISOString(), reason: "change",
});

describe("bins and intervals", () => {
  it("maps minutes to the six contract bins", () => {
    expect([0, 4, 5, 9, 10, 14, 15, 29, 30, 59, 60, 300].map(binOf)).toEqual([0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5]);
  });

  it("reads rows as intervals by line and source", () => {
    expect(intervalOfRow("yamanote", { kind: "normal", delayMinutes: null, source: "jreast" })).toEqual({ lo: 0, hi: 15 });
    expect(intervalOfRow("yamanote", { kind: "delayed", delayMinutes: null, source: "jreast" })).toEqual({ lo: 15, hi: Infinity });
    expect(intervalOfRow("tohoku", { kind: "normal", delayMinutes: null, source: "jreast" })).toEqual({ lo: 0, hi: 30 });
    expect(intervalOfRow("tokaido", { kind: "normal", delayMinutes: null, source: "jrcentral" })).toEqual({ lo: 0, hi: 5 }); // JR Central reports >= 5
    expect(intervalOfRow("sanyo", { kind: "normal", delayMinutes: null, source: "jrwest" })).toEqual({ lo: 0, hi: 10 });
    expect(intervalOfRow("tokaido", { kind: "delayed", delayMinutes: 12, source: "jrcentral" })).toEqual({ lo: 12, hi: 13 });
    expect(intervalOfRow("metroGinza", { kind: "suspended", delayMinutes: null, source: "odpt" })).toEqual({ lo: 60, hi: Infinity });
    expect(intervalOfRow("metroGinza", { kind: "unknown", delayMinutes: null, source: "odpt" })).toBeNull();
    expect(binMask({ lo: 0, hi: 15 })).toBe(0b000111);
    expect(binMask({ lo: 12, hi: 13 })).toBe(0b000100);
    expect(binMask({ lo: 60, hi: Infinity })).toBe(0b100000);
    expect(lineFamily("tokaido")).toBe("shinkansen");
    expect(lineFamily("keiyo")).toBe("jrEastKanto");
    expect(lineFamily("toeiOedo")).toBe("subway");
    expect(lineFamily("keikyuMain")).toBe("private");
  });

  it("takes the worst state in [t - 5, t + 30] and treats gaps as missing", () => {
    const rows = [row(T0 - 10 * 60_000, "yamanote", "normal"), row(T0 + 10 * 60_000, "yamanote", "delayed", 20), row(T0 + 40 * 60_000, "yamanote", "normal")].map((r) => ({ t: Date.parse(r.observedAt), row: r }));
    expect(windowInterval("yamanote", rows, T0)).toEqual({ lo: 20, hi: 21 });
    expect(windowInterval("yamanote", rows, T0 + 60 * 60_000)).toEqual({ lo: 0, hi: 15 });
    expect(windowInterval("yamanote", rows, T0 + 200 * 60_000)).toBeNull(); // nothing for > 75 min
    expect(windowInterval("yamanote", rows, T0 - 60 * 60_000)).toBeNull(); // no row before the window
  });

  it("checks coverage only where the observation can tell", () => {
    expect(coveredBy({ lo: 0, hi: 15 }, 15)).toBe(1);
    expect(coveredBy({ lo: 0, hi: 15 }, 10)).toBeNull();
    expect(coveredBy({ lo: 20, hi: 21 }, 15)).toBe(0);
    expect(roundUpToObservable("yamanote", 5)).toBe(15);
    expect(roundUpToObservable("tohoku", 15)).toBe(30);
    expect(roundUpToObservable("tokaido", 10)).toBe(10);
    expect(roundUpToObservable("tokaido", Infinity)).toBe(Infinity);
  });
});

describe("Shinkansen bins from ordinal thresholds", () => {
  it("keeps P(>=10), P(>=15), P(>=30) exactly and splits classes by the within-class shape", () => {
    const p = binsFromThresholds(0.2, 0.12, 0.05, { share5: 0.25, share60: 0.4 });
    expect(p.reduce((a, b) => a + b, 0)).toBeCloseTo(1, 12);
    expect(p[2]! + p[3]! + p[4]! + p[5]!).toBeCloseTo(0.2, 12);
    expect(p[3]! + p[4]! + p[5]!).toBeCloseTo(0.12, 12);
    expect(p[4]! + p[5]!).toBeCloseTo(0.05, 12);
    expect(p[1]! / (p[0]! + p[1]!)).toBeCloseTo(0.25, 12);
    expect(p[5]! / (p[4]! + p[5]!)).toBeCloseTo(0.4, 12);
    expect(withinClassShares(p)).toEqual({ share5: expect.closeTo(0.25, 10), share60: expect.closeTo(0.4, 10) });
  });

  it("repairs non-monotone inputs instead of producing negative mass", () => {
    const p = binsFromThresholds(0.1, 0.12, 0.2, { share5: 0.1, share60: 0.3 });
    expect(p.every((v) => v >= 0)).toBe(true);
    expect(p[4]! + p[5]!).toBeCloseTo(0.2, 12);
  });
});

describe("censored multinomial EM (Turnbull + Dirichlet)", () => {
  it("recovers the identified bins from interval-censored windows and follows the prior inside censored sets", () => {
    const truth = [0.55, 0.2, 0.1, 0.08, 0.05, 0.02];
    const r = rng(11);
    const counts: Record<number, number> = {};
    for (let i = 0; i < 40_000; i++) {
      let u = r();
      let k = 0;
      while (k < 5 && u >= truth[k]!) u -= truth[k++]!;
      // Half the windows come from a source that only says "below 15", the other half are exact.
      const mask = i % 2 === 0 && k <= 2 ? 0b111 : 1 << k;
      counts[mask] = (counts[mask] ?? 0) + 1;
    }
    const p = fitCensoredMultinomial(counts, BASE_SHAPE, 20);
    for (let k = 0; k < 6; k++) expect(Math.abs(p[k]! - truth[k]!)).toBeLessThan(0.01);
  });

  it("is the prior with no data and moves towards the data with more", () => {
    expect(fitCensoredMultinomial({}, BASE_SHAPE, 20)).toEqual([...BASE_SHAPE]);
    const few = fitCensoredMultinomial({ [1 << 5]: 5 }, BASE_SHAPE, 20);
    const many = fitCensoredMultinomial({ [1 << 5]: 500 }, BASE_SHAPE, 20);
    expect(few[5]).toBeGreaterThan(BASE_SHAPE[5]!);
    expect(many[5]).toBeGreaterThan(few[5]!);
    expect(few[5]).toBeCloseTo((5 + 20 * 0.01) / 25, 6); // posterior mode under Dir(kappa m + 1)
  });
});

describe("live conditioning and rounding", () => {
  it("truncates at the live delay with probability pStay, else keeps the base", () => {
    const base = [0.6, 0.2, 0.08, 0.06, 0.04, 0.02];
    // At a bin edge the truncation is exact; inside a bin the six-bin form can only spread it uniformly.
    const stay = conditionOnLive(base, 15, 1);
    expect(probAtLeast(stay, 15)).toBeCloseTo(1, 10);
    const half = conditionOnLive(base, 30, 0.5);
    expect(probAtLeast(half, 30)).toBeCloseTo(0.5 + 0.5 * probAtLeast(base, 30), 10);
    const mid = conditionOnLive(base, 20, 1);
    expect(mid[0]! + mid[1]! + mid[2]!).toBeCloseTo(0, 12);
    expect(mid[3]! / (mid[4]! + mid[5]!)).toBeCloseTo((base[3]! * 10) / 15 / (base[4]! + base[5]!), 10);
    expect(conditionOnLive(base, 60, 0)).toEqual(base.map((v) => expect.closeTo(v, 12)));
    expect(conditionOnLive([1, 0, 0, 0, 0, 0], 45, 1)[4]).toBeCloseTo(1, 12); // no base mass above: point mass
  });

  it("rounds to 4 decimals and still sums to exactly 1", () => {
    const p = roundProbabilities([1 / 3, 1 / 3, 1 / 3, 0, 0, 0]);
    expect(p.reduce((a, b) => a + b, 0)).toBeCloseTo(1, 12);
    expect(Math.round(p.reduce((a, b) => a + b, 0) * 1e4)).toBe(1e4);
  });
});

describe("empirical prior", () => {
  /** Ten weeks on two commuter lines: chuoRapid delayed 20 min every working-day 08:00-08:30 JST, else normal. */
  function rows(): LineObservation[] {
    const out: LineObservation[] = [];
    for (let t = T0 - 70 * 86_400_000; t < T0; t += 5 * 60_000) {
      const p = jst(t);
      const rush = dayType(t) === "work" && p.hour === 8 && p.minute < 30;
      out.push(row(t, "chuoRapid", rush ? "delayed" : "normal", rush ? 20 : null));
      out.push(row(t, "keiyo", "normal"));
    }
    return out;
  }

  it("streams windows exactly like the direct computation", async () => {
    const data = rows().filter((r) => r.line === "keiyo");
    const from = T0 - 3 * 86_400_000;
    const got: [number, string][] = [];
    const s = new WindowStream(from, T0, (_l, t, iv) => got.push([t, JSON.stringify(iv)]));
    for (const r of data) s.push(r);
    s.finish(T0);
    const all = data.map((r) => ({ t: Date.parse(r.observedAt), row: r }));
    expect(got.length).toBeGreaterThan(100);
    for (const [t, iv] of got) expect(iv).toBe(JSON.stringify(windowInterval("keiyo", all, t)));
  });

  it("learns the rush-hour delay for its cell, keeps other cells near the network level", async () => {
    const store = new MemoryHistoryStore({ capacity: 1_000_000 });
    await store.appendLines(rows());
    const counts = await buildEmpiricalCounts(store, new Date(T0 - 56 * 86_400_000), new Date(T0));
    expect(counts.windows).toBeGreaterThan(5000);
    const prior = new EmpiricalPrior(counts);
    const rush = prior.distribution("chuoRapid", new Date(Date.parse("2026-10-05T23:00:00Z"))); // Tue 08:00 JST
    expect(rush[3]).toBeGreaterThan(0.6); // [15, 30)
    const noon = prior.distribution("chuoRapid", new Date(Date.parse("2026-10-06T03:00:00Z")));
    expect(noon[3]).toBeLessThan(0.1);
    expect(counts.cells[cellKey("chuoRapid", 8, "work")]).toBeDefined();
    // A line with no history at all falls back to the commuter network level.
    const none = prior.distribution("metroGinza", new Date(T0));
    expect(none.reduce((a, b) => a + b, 0)).toBeCloseTo(1, 10);
    expect(none[0]! + none[1]! + none[2]!).toBeGreaterThan(0.8);
  });

  it("is the base shape with no history", () => {
    expect(new EmpiricalPrior(null).distribution("yamanote", new Date(T0)).map((v) => Math.round(v * 1e9) / 1e9)).toEqual([...BASE_SHAPE]);
  });
});

describe("DelayDistributionService conformal tracking", () => {
  it("issues self-forecasts, resolves them from history and updates alpha_t per family", async () => {
    let now = T0;
    const store = new MemoryHistoryStore({ capacity: 1_000_000 });
    const kv = new MemoryKeyValueStore();
    const statuses = new Map<LineId, LineStatus>();
    const svc = new DelayDistributionService({
      predictor: null,
      history: store,
      aggregator: { get: async (line) => statuses.get(line) ?? { line, kind: "normal", delayMinutes: null, message: null, source: "odpt", fetchedAt: new Date(now).toISOString() } },
      kv,
      now: () => new Date(now),
      logger: { log: () => {}, warn: () => {} },
    });
    await svc.init({ buildPrior: false });
    // The subway is delayed 20 min all the time (but the status the tracker sees says normal): every forecast misses.
    for (let i = 0; i < 40; i++) {
      await store.appendLines([row(now, "metroGinza", "delayed", 20, "odpt"), row(now, "keiyo", "normal")]);
      await svc.track();
      now += 5 * 60_000;
    }
    const sub = svc.aciState("subway");
    const jr = svc.aciState("jrEastKanto");
    expect(sub.n).toBeGreaterThan(5);
    expect(sub.misses).toBe(sub.n);
    expect(sub.alphaT).toBeLessThan(0.1);
    expect(jr.n).toBeGreaterThan(5);
    expect(jr.misses).toBe(0);
    expect(jr.alphaT).toBeGreaterThan(0.1);
    expect(await kv.get("ml:aci:v1")).not.toBeNull();
    // A fresh service resumes from the KV store.
    const again = new DelayDistributionService({ predictor: null, history: store, aggregator: { get: async () => { throw new Error("x"); } }, kv, now: () => new Date(now) });
    await again.init({ buildPrior: false });
    expect(again.aciState("subway").n).toBe(sub.n);
  });
});
