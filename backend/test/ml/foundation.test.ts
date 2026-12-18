import { describe, expect, it } from "vitest";
import { StatusAggregator } from "../../src/aggregator.js";
import { createApp } from "../../src/app.js";
import { MemoryKeyValueStore } from "../../src/history/kv.js";
import { MemoryHistoryStore } from "../../src/history/store.js";
import type { LineObservation } from "../../src/history/types.js";
import { recalibrateUpperTail } from "../../src/ml/conformal.js";
import { BASE_SHAPE, probAtLeast, roundProbabilities } from "../../src/ml/distribution.js";
import { DelayDistributionService } from "../../src/ml/distributionService.js";
import { buildEmpiricalCounts, EmpiricalPrior } from "../../src/ml/empirical.js";
import { CSV_HEADER, historyCsv } from "../../src/ml/foundation/export.js";
import { brierAt, censoredCrps, decide, emptySums, addScore, evaluateGate, GATE_MIN_WINDOWS } from "../../src/ml/foundation/gate.js";
import { binsFromRun, exceedance, stepsForWindow } from "../../src/ml/foundation/quantiles.js";
import { validateUpload } from "../../src/ml/foundation/schema.js";
import { FoundationForecastService } from "../../src/ml/foundation/service.js";
import type { ForecastRun, FoundationUpload } from "../../src/ml/foundation/types.js";
import { rng } from "../../src/ml/linalg.js";
import type { LineId, LineStatusKind } from "../../src/types.js";
import { InMemoryDeviceStore } from "../../src/store/devices.js";
import { FakeProvider, quiet, status } from "../helpers.js";

const NOW = new Date("2026-12-15T06:00:00Z");
const H = 3_600_000;
const MIN = 60_000;
const DAY = 24 * H;
const LEVELS = [0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7, 0.8, 0.9];
const ADMIN = "admin-secret-token";

const zeros = (n = LEVELS.length) => new Array<number>(n).fill(0);
const flat = (v: number) => LEVELS.map(() => v);
const iso = (t: number) => new Date(t).toISOString();

function row(line: LineId, t: number, kind: LineStatusKind, delayMinutes: number | null = null): LineObservation {
  return { observedAt: iso(t), line, kind, delayMinutes, source: "jreast-kanto", message: null, fetchedAt: iso(t), reason: "heartbeat" };
}

/** Commuter history every 5 min: on most days an incident ("delayed", 15+ min) of 1-3 h at a random time. */
function commuterHistory(lines: LineId[], from: number, to: number, seed = 7): { rows: LineObservation[]; delayed: (line: LineId, t: number) => boolean } {
  const r = rng(seed);
  const incidents = new Map<LineId, [number, number][]>();
  for (const line of lines) {
    const list: [number, number][] = [];
    for (let d = from; d < to; d += DAY) {
      if (r() < 0.7) {
        const s = d + Math.floor(r() * 280) * 5 * MIN;
        list.push([s, s + (12 + Math.floor(r() * 24)) * 5 * MIN]);
      }
    }
    incidents.set(line, list);
  }
  const delayed = (line: LineId, t: number) => incidents.get(line)!.some(([a, b]) => t >= a && t < b);
  const rows: LineObservation[] = [];
  for (let t = from; t < to; t += 5 * MIN) for (const line of lines) rows.push(delayed(line, t) ? row(line, t, "delayed") : row(line, t, "normal"));
  return { rows, delayed };
}

function run(issuedAt: number, lines: Partial<Record<LineId, number[][]>>): ForecastRun {
  return { issuedAt: iso(issuedAt), lines };
}

function upload(over: Partial<FoundationUpload> = {}): FoundationUpload {
  return {
    schemaVersion: 1,
    model: "chronos-bolt-small",
    modelRevision: null,
    createdAt: iso(NOW.getTime()),
    stepMinutes: 60,
    quantileLevels: LEVELS,
    forecast: run(NOW.getTime(), { yamanote: Array.from({ length: 36 }, () => zeros()) }),
    hindcasts: [],
    ...over,
  };
}

describe("quantiles -> exceedance -> six bins", () => {
  const noTail = () => 0;
  it("interpolates the piecewise-linear CDF between the knots", () => {
    const q = [0, 1, 2, 3, 4, 5, 6, 7, 8];
    expect(exceedance(LEVELS, q, 4, noTail)).toBeCloseTo(0.5, 12); // F(4-) = 0.5 (4 is the median knot)
    expect(exceedance(LEVELS, q, 4.5, noTail)).toBeCloseTo(0.45, 12);
    expect(exceedance(LEVELS, q, 0, noTail)).toBe(1);
    // Below the first positive quantile: linear from the origin.
    expect(exceedance(LEVELS, [10, 20, 30, 40, 50, 60, 70, 80, 90], 5, noTail)).toBeCloseTo(0.95, 12);
  });

  it("uses the empirical tail beyond the last quantile, capped at 1 - tau_K", () => {
    expect(exceedance(LEVELS, zeros(), 15, () => 0.03)).toBeCloseTo(0.03, 12);
    expect(exceedance(LEVELS, zeros(), 15, () => 0.4)).toBeCloseTo(0.1, 12);
    // Ties: eight quantiles at 0 and the last at 20 -> P(L >= 15) is between the 0.8 and 0.9 knots.
    expect(exceedance(LEVELS, [0, 0, 0, 0, 0, 0, 0, 0, 20], 15, noTail)).toBeCloseTo(1 - (0.8 + 0.1 * 0.75), 12);
  });

  it("all-zero quantiles reproduce the prior; a forecast disruption moves the mass to 15+", () => {
    const emp = [0.7, 0.12, 0.08, 0.05, 0.03, 0.02];
    const quiet = run(NOW.getTime(), { yamanote: Array.from({ length: 36 }, () => zeros()) });
    const p = binsFromRun(quiet, 60, LEVELS, "yamanote", NOW.getTime() + 3 * H, emp)!;
    p.forEach((v, k) => expect(v).toBeCloseTo(emp[k]!, 10));
    const rows = Array.from({ length: 36 }, (_, k) => (k === 3 ? [0, 0, 0, 15, 20, 25, 30, 45, 70] : zeros()));
    const busy = run(NOW.getTime(), { yamanote: rows });
    const b = binsFromRun(busy, 60, LEVELS, "yamanote", NOW.getTime() + 3 * H + 10 * MIN, emp)!;
    expect(b.reduce((s, v) => s + v, 0)).toBeCloseTo(1, 12);
    expect(probAtLeast(b, 15)).toBeCloseTo(0.6, 10); // F(15-) = 0.4 (15 is the 0.4 knot)
    expect(probAtLeast(b, 30)).toBeCloseTo(0.3, 10);
    expect(probAtLeast(b, 60)).toBeCloseTo(1 - (0.8 + (0.1 * 15) / 25), 10);
    // Below 15 the split follows the prior's shape.
    expect(b[1]! / b[0]!).toBeCloseTo(emp[1]! / emp[0]!, 10);
  });

  it("takes the steps the window [at - 5, at + 30) overlaps, and refuses times it does not cover", () => {
    const r = run(NOW.getTime(), { yamanote: Array.from({ length: 36 }, () => zeros()) });
    expect(stepsForWindow(r, 60, 36, NOW.getTime())).toEqual([0]);
    expect(stepsForWindow(r, 60, 36, NOW.getTime() + H)).toEqual([0, 1]);
    expect(stepsForWindow(r, 60, 36, NOW.getTime() + H + 10 * MIN)).toEqual([1]);
    expect(stepsForWindow(r, 60, 36, NOW.getTime() + H + 40 * MIN)).toEqual([1, 2]);
    expect(binsFromRun(r, 60, LEVELS, "yamanote", NOW.getTime() - MIN, BASE_SHAPE)).toBeNull();
    expect(binsFromRun(r, 60, LEVELS, "yamanote", NOW.getTime() + 36 * H - 20 * MIN, BASE_SHAPE)).toBeNull();
    expect(binsFromRun(r, 60, LEVELS, "keiyo", NOW.getTime() + H, BASE_SHAPE)).toBeNull();
  });
});

describe("ingestion validation", () => {
  it("accepts a valid set", () => {
    const v = validateUpload(upload({ hindcasts: [run(NOW.getTime() - DAY, { yamanote: Array.from({ length: 24 }, () => zeros()) })] }), NOW);
    expect(v.ok).toBe(true);
  });
  it("rejects schema errors", () => {
    const bad = validateUpload({ ...upload(), schemaVersion: 2 }, NOW);
    expect(bad.ok).toBe(false);
    expect(validateUpload({ ...upload(), model: "Chronos Bolt!" }, NOW).ok).toBe(false);
    expect(validateUpload({ ...upload(), stepMinutes: 45 }, NOW).ok).toBe(false);
    expect(validateUpload({ ...upload(), forecast: { issuedAt: "yesterday", lines: {} } }, NOW).ok).toBe(false);
    expect(validateUpload("nope", NOW).ok).toBe(false);
  });
  it("rejects non-monotone quantiles and levels, wrong widths, bad values and unknown lines", () => {
    const rows = Array.from({ length: 36 }, () => zeros());
    rows[5] = [0, 0, 0, 3, 2, 4, 5, 6, 7];
    const v = validateUpload(upload({ forecast: run(NOW.getTime(), { yamanote: rows }) }), NOW);
    expect(v.ok).toBe(false);
    if (!v.ok) expect(v.issues[0]).toEqual({ path: "forecast.lines.yamanote.5.4", message: "quantiles must be non-decreasing across levels" });
    expect(validateUpload(upload({ quantileLevels: [0.1, 0.5, 0.5, 0.6, 0.7, 0.8, 0.85, 0.9, 0.95] }), NOW).ok).toBe(false);
    const short = Array.from({ length: 36 }, () => [0, 0, 0]);
    expect(validateUpload(upload({ forecast: run(NOW.getTime(), { yamanote: short }) }), NOW).ok).toBe(false);
    const neg = Array.from({ length: 36 }, () => zeros());
    neg[0] = flat(-1);
    expect(validateUpload(upload({ forecast: run(NOW.getTime(), { yamanote: neg }) }), NOW).ok).toBe(false);
    expect(validateUpload(upload({ forecast: run(NOW.getTime(), { nowhere: Array.from({ length: 36 }, () => zeros()) } as never) }), NOW).ok).toBe(false);
  });
  it("enforces the horizon: >= 36 h ahead, aligned, fresh, hindcasts out of sample", () => {
    const fc = (n: number, t = NOW.getTime()) => run(t, { yamanote: Array.from({ length: n }, () => zeros()) });
    expect(validateUpload(upload({ forecast: fc(35) }), NOW).ok).toBe(false);
    expect(validateUpload(upload({ forecast: fc(48) }), NOW).ok).toBe(true);
    expect(validateUpload(upload({ forecast: fc(49) }), NOW).ok).toBe(false);
    expect(validateUpload(upload({ stepMinutes: 15, forecast: fc(144) }), NOW).ok).toBe(true);
    expect(validateUpload(upload({ forecast: fc(36, NOW.getTime() + 30 * MIN) }), NOW).ok).toBe(false); // not aligned
    expect(validateUpload(upload({ forecast: fc(36, NOW.getTime() - 13 * H) }), NOW).ok).toBe(false); // stale
    const overlap = run(NOW.getTime() - 12 * H, { yamanote: Array.from({ length: 24 }, () => zeros()) });
    expect(validateUpload(upload({ hindcasts: [overlap] }), NOW).ok).toBe(false);
    const h = run(NOW.getTime() - DAY, { yamanote: Array.from({ length: 24 }, () => zeros()) });
    expect(validateUpload(upload({ hindcasts: [h, h] }), NOW).ok).toBe(false); // duplicate origin
  });
});

describe("history export (15-min CSV bins)", () => {
  async function csv(rows: LineObservation[], from: number, to: number, lines?: Set<LineId>) {
    const store = new MemoryHistoryStore({ logger: quiet });
    await store.appendLines(rows);
    let out = "";
    for await (const chunk of historyCsv(store, new Date(from), new Date(to), lines)) out += chunk;
    return out.trim().split("\n");
  }

  it("carries the state forward, keeps the worst kind and lower bound per bin, and leaves gaps and unknowns out", async () => {
    const t0 = NOW.getTime();
    const rows = [
      row("yamanote", t0 - 10 * MIN, "normal"),
      row("yamanote", t0 + 20 * MIN, "delayed"), // bin 06:15: normal carried + delayed -> 15
      row("yamanote", t0 + 25 * MIN, "delayed", 25),
      row("yamanote", t0 + 50 * MIN, "suspended"),
      row("yamanote", t0 + 70 * MIN, "normal"),
      row("yamanote", t0 + 80 * MIN, "unknown"), // from here on unknown: no bins
      row("keiyo", t0 + 5 * MIN, "notice"),
      row("tokaido", t0 + 5 * MIN, "delayed", 12),
    ];
    const lines = await csv(rows, t0, t0 + 2 * H);
    expect(lines[0]).toBe(CSV_HEADER);
    const y = lines.filter((l) => l.startsWith("yamanote,"));
    expect(y).toEqual([
      "yamanote,2026-12-15T06:00Z,0,normal",
      "yamanote,2026-12-15T06:15Z,25,delayed",
      "yamanote,2026-12-15T06:30Z,25,delayed",
      "yamanote,2026-12-15T06:45Z,60,suspended",
      "yamanote,2026-12-15T07:00Z,60,suspended",
      "yamanote,2026-12-15T07:15Z,0,normal",
    ]);
    expect(lines).toContain("keiyo,2026-12-15T06:00Z,0,notice");
    expect(lines).toContain("tokaido,2026-12-15T06:00Z,12,delayed");
    // keiyo's last row is carried for at most 75 min.
    const k = lines.filter((l) => l.startsWith("keiyo,"));
    expect(k.at(-1)).toBe("keiyo,2026-12-15T07:15Z,0,notice");
    expect(k).toHaveLength(6);
  });

  it("filters lines and treats a recorder gap as missing", async () => {
    const t0 = NOW.getTime();
    const rows = [row("yamanote", t0, "normal"), row("keiyo", t0, "normal"), row("yamanote", t0 + 3 * H, "delayed")];
    const lines = await csv(rows, t0, t0 + 3.5 * H, new Set<LineId>(["yamanote"]));
    expect(lines.some((l) => l.startsWith("keiyo"))).toBe(false);
    const times = lines.slice(1).map((l) => l.split(",")[1]);
    expect(times).toContain("2026-12-15T07:15Z");
    expect(times).not.toContain("2026-12-15T07:30Z");
    expect(lines.at(-1)).toBe("yamanote,2026-12-15T09:15Z,15,delayed");
  });
});

describe("rolling backtest gate", () => {
  it("scores intervals only where the observation decides the threshold", () => {
    const p = [0.7, 0.12, 0.08, 0.05, 0.03, 0.02];
    expect(brierAt(p, { lo: 0, hi: 15 }, 10)).toBeNull();
    expect(brierAt(p, { lo: 0, hi: 15 }, 15)).toBeCloseTo(0.1 ** 2, 12);
    expect(brierAt(p, { lo: 15, hi: Infinity }, 15)).toBeCloseTo(0.9 ** 2, 12);
    // A suspension forecast against a suspension scores 0 (decided up to 60, the reference agrees above).
    expect(censoredCrps([0, 0, 0, 0, 0, 1], { lo: 60, hi: Infinity }, BASE_SHAPE)).toBeCloseTo(0, 12);
    // Undecided thresholds use the reference's conditional: the reference itself pays only its own variance,
    // and a forecaster that matches the reference's conditional inside the interval beats one that does not.
    const ref = [0.7, 0.12, 0.08, 0.05, 0.03, 0.02];
    const iv = { lo: 15, hi: Infinity };
    const sharp = [0, 0, 0, 0.05 / 0.1, 0.03 / 0.1, 0.02 / 0.1]; // = ref | Y >= 15
    const off = [0, 0, 0, 0, 0, 1];
    expect(censoredCrps(sharp, iv, ref)).toBeLessThan(censoredCrps(off, iv, ref));
    expect(censoredCrps(sharp, iv, ref)).toBeLessThan(censoredCrps(ref, iv, ref));
  });

  it("needs enough windows and events before it lets a model serve", () => {
    const m = emptySums();
    const p = emptySums();
    for (let i = 0; i < GATE_MIN_WINDOWS - 1; i++) {
      addScore(m, [1, 0, 0, 0, 0, 0], { lo: 0, hi: 15 }, BASE_SHAPE);
      addScore(p, BASE_SHAPE, { lo: 0, hi: 15 }, BASE_SHAPE);
    }
    expect(decide(m, p)).toMatchObject({ useModel: false, reason: expect.stringContaining("scored windows") });
    addScore(m, [1, 0, 0, 0, 0, 0], { lo: 0, hi: 15 }, BASE_SHAPE);
    addScore(p, BASE_SHAPE, { lo: 0, hi: 15 }, BASE_SHAPE);
    expect(decide(m, p)).toMatchObject({ useModel: false, reason: expect.stringContaining("15+") });
  });

  async function fixture() {
    const lines: LineId[] = ["chuoRapid", "keiyo"];
    const from = NOW.getTime() - 28 * DAY;
    const h = commuterHistory(lines, from, NOW.getTime());
    const history = new MemoryHistoryStore({ capacity: 100_000, logger: quiet });
    await history.appendLines(h.rows);
    const prior = new EmpiricalPrior(await buildEmpiricalCounts(history, new Date(from), NOW, NOW));
    return { history, prior, delayed: h.delayed };
  }

  /** 14 daily hindcasts of 24 h: chuoRapid from an oracle (knows the incidents), keiyo from random noise. */
  function hindcasts(delayed: (l: LineId, t: number) => boolean, seed = 3): ForecastRun[] {
    const r = rng(seed);
    const out: ForecastRun[] = [];
    for (let d = 14; d >= 1; d--) {
      const t0 = NOW.getTime() - d * DAY;
      const oracle = Array.from({ length: 24 }, (_, k) => {
        let hit = false;
        for (let m = 0; m < 60; m += 5) hit ||= delayed("chuoRapid", t0 + k * H + m * MIN);
        return hit ? flat(15) : zeros();
      });
      const noise = Array.from({ length: 24 }, () => (r() < 0.15 ? flat(30) : zeros()));
      out.push(run(t0, { chuoRapid: oracle, keiyo: noise }));
    }
    return out;
  }

  it("picks the model on a line where it forecasts better and keeps the prior where it does not", async () => {
    const { history, prior, delayed } = await fixture();
    const gate = await evaluateGate({ history, prior: (l, at) => prior.distribution(l, at), priorVersion: prior.version, now: () => NOW }, hindcasts(delayed), 60, LEVELS);
    expect(gate.hindcasts).toBe(14);
    const good = gate.lines.chuoRapid!;
    const bad = gate.lines.keiyo!;
    expect(good.n).toBeGreaterThanOrEqual(300);
    expect(good.events15).toBeGreaterThanOrEqual(3);
    expect(good.useModel).toBe(true);
    expect(good.model.crps!).toBeLessThan(good.prior.crps!);
    expect(good.model.brier15!).toBeLessThan(good.prior.brier15!);
    expect(good.model.brier10).toBeNull(); // commuter "normal" never decides 10 min
    expect(bad.useModel).toBe(false);
    expect(bad.model.crps!).toBeGreaterThan(bad.prior.crps!);
  });

  it("serves the model only for gated lines, always through ACI, and leaves Shinkansen and other times alone", async () => {
    const { history, prior, delayed } = await fixture();
    const kv = new MemoryKeyValueStore();
    const aggregator = new StatusAggregator([new FakeProvider("jreast-kanto", ["chuoRapid", "keiyo"], () => [status("chuoRapid", "normal"), status("keiyo", "normal")])], { logger: quiet });
    const distributions = new DelayDistributionService({ predictor: null, history, aggregator, kv, now: () => NOW, logger: quiet });
    distributions.setPrior(prior);
    const foundation = new FoundationForecastService({ kv, history, prior: () => distributions.empiricalPrior(), now: () => NOW, logger: quiet });
    distributions.foundation = foundation;
    // Live forecast: an incident on chuoRapid 3-5 h ahead.
    const live = Array.from({ length: 36 }, (_, k) => (k >= 3 && k < 5 ? [0, 0, 0, 0, 15, 15, 20, 30, 40] : zeros()));
    const res = await foundation.ingest(upload({ forecast: run(NOW.getTime(), { chuoRapid: live, keiyo: Array.from({ length: 36 }, () => flat(30)) }), hindcasts: hindcasts(delayed) }));
    expect(res.ok).toBe(true);
    if (res.ok) expect(res.set.forecast.servedLines).toEqual(["chuoRapid"]);

    const at = new Date(NOW.getTime() + 3 * H + 15 * MIN);
    const d = await distributions.get("chuoRapid", at);
    expect(d.source).toBe("model");
    expect(d.modelVersion).toBe("foundation-chronos-bolt-small-2026-12-15");
    const raw = (await distributions.base("chuoRapid", at)).probs;
    const alphaT = distributions.aciState("jrEastKanto").alphaT;
    expect(d.probabilities).toEqual(roundProbabilities(recalibrateUpperTail(raw, alphaT)));
    expect(probAtLeast(d.probabilities, 15)).toBeGreaterThan(0.4);
    // keiyo failed the gate: prior, although its forecast screams.
    expect((await distributions.get("keiyo", at)).modelVersion).toBe("empirical-v1");
    // Beyond the 36 h horizon: prior again.
    expect((await distributions.get("chuoRapid", new Date(NOW.getTime() + 40 * H))).modelVersion).toBe("empirical-v1");

    // Persisted: a fresh service reloads the set from the KV store.
    const again = new FoundationForecastService({ kv, history, prior: () => prior, now: () => NOW });
    await again.init();
    expect(again.serves("chuoRapid", at)).toBe(true);
    expect(again.serves("keiyo", at)).toBe(false);
  });
});

describe("admin routes and commuter /v1/forecast", () => {
  async function setup(opts: { history?: boolean } = {}) {
    const history = new MemoryHistoryStore({ capacity: 100_000, logger: quiet });
    const from = NOW.getTime() - 28 * DAY;
    const h = commuterHistory(["chuoRapid"], from, NOW.getTime());
    if (opts.history) await history.appendLines(h.rows);
    const kv = new MemoryKeyValueStore();
    const aggregator = new StatusAggregator([new FakeProvider("jreast-kanto", ["chuoRapid", "yamanote"], () => [status("chuoRapid", "normal"), status("yamanote", "normal")])], { logger: quiet });
    const distributions = new DelayDistributionService({ predictor: null, history, aggregator, kv, now: () => NOW, logger: quiet });
    distributions.setPrior(new EmpiricalPrior(await buildEmpiricalCounts(history, new Date(from), NOW, NOW)));
    const foundation = new FoundationForecastService({ kv, history, prior: () => distributions.empiricalPrior(), now: () => NOW, logger: quiet });
    distributions.foundation = foundation;
    const app = createApp({
      aggregator,
      store: new InMemoryDeviceStore(),
      now: () => NOW,
      forecast: {
        predictor: { forecast: async () => { throw new Error("unused"); }, reload: async () => null, current: () => null } as never,
        retrain: async () => { throw new Error("unused"); },
        adminToken: ADMIN,
        distributions,
        foundation: { service: foundation, history },
        logger: { error: () => {} },
      },
    });
    return { app, foundation, delayed: h.delayed };
  }
  const auth = { authorization: `Bearer ${ADMIN}` };
  const post = (app: Awaited<ReturnType<typeof setup>>["app"], body: string, headers: Record<string, string> = auth) =>
    app.request("/v1/admin/foundation-forecast", { method: "POST", body, headers: { "content-type": "application/json", ...headers } });

  it("exports CSV only with the admin token", async () => {
    const { app } = await setup({ history: true });
    expect((await app.request("/v1/admin/history-export")).status).toBe(401);
    expect((await app.request("/v1/admin/history-export?lines=nope", { headers: auth })).status).toBe(400);
    const res = await app.request("/v1/admin/history-export?days=2&lines=commuter", { headers: auth });
    expect(res.status).toBe(200);
    expect(res.headers.get("content-type")).toContain("text/csv");
    const lines = (await res.text()).trim().split("\n");
    expect(lines[0]).toBe(CSV_HEADER);
    expect(lines.length).toBeGreaterThan(2 * 96 - 5);
    expect(lines[1]).toMatch(/^chuoRapid,2026-12-1\dT\d\d:\d\dZ,(0|15),(normal|delayed)$/);
  });

  it("ingests a valid upload (larger than the default 64 KB limit), rejects invalid ones", async () => {
    const { app, delayed } = await setup({ history: true });
    expect((await post(app, "{}", {})).status).toBe(401);
    expect((await post(app, "not json")).status).toBe(400);
    const bad = await post(app, JSON.stringify({ ...upload(), quantileLevels: [0.9, 0.5, 0.1] }));
    expect(bad.status).toBe(400);
    expect(((await bad.json()) as { error: string }).error).toBe("invalid_forecast");
    const hc: ForecastRun[] = [];
    for (let d = 14; d >= 1; d--) {
      const t0 = NOW.getTime() - d * DAY;
      hc.push(run(t0, { chuoRapid: Array.from({ length: 24 }, (_, k) => ([0, 15, 30, 45].some((m) => delayed("chuoRapid", t0 + k * H + m * MIN)) ? flat(15) : zeros())) }));
    }
    const body = JSON.stringify(upload({ forecast: run(NOW.getTime(), { chuoRapid: Array.from({ length: 36 }, () => [0, 0, 0, 0, 0, 0, 0, 0.1, 0.2]) }), hindcasts: hc }));
    // Pad with extra (valid) lines to go past 64 KB.
    const big = JSON.parse(body) as FoundationUpload;
    for (const l of ["yamanote", "keiyo", "saikyo", "nambu", "musashino", "jobanRapid", "takasaki", "utsunomiya", "yokosuka", "sobuRapid", "chuoSobuLocal", "metroGinza", "metroTozai", "toeiOedo"] as LineId[]) big.forecast.lines[l] = Array.from({ length: 36 }, () => [0, 0.11, 0.22, 0.33, 0.44, 0.55, 0.66, 0.77, 0.88]);
    for (const h of big.hindcasts) for (const l of ["yamanote", "keiyo", "saikyo"] as LineId[]) h.lines[l] = Array.from({ length: 24 }, () => [0, 0.11, 0.22, 0.33, 0.44, 0.55, 0.66, 0.77, 0.88]);
    const text = JSON.stringify(big);
    expect(text.length).toBeGreaterThan(64 * 1024);
    const ok = await post(app, text);
    expect(ok.status).toBe(200);
    const b = (await ok.json()) as { ok: boolean; modelVersion: string; forecast: { servedLines: string[] }; gate: { lines: Record<string, { useModel: boolean }> } };
    expect(b.ok).toBe(true);
    expect(b.modelVersion).toBe("foundation-chronos-bolt-small-2026-12-15");
    expect(b.forecast.servedLines).toContain("chuoRapid");
    expect(b.gate.lines.yamanote!.useModel).toBe(false); // no history for it
    const summary = (await (await app.request("/v1/admin/foundation-forecast", { headers: auth })).json()) as { set: { modelVersion: string } };
    expect(summary.set.modelVersion).toBe(b.modelVersion);
    // Over 2 MB: refused before parsing.
    expect((await post(app, " ".repeat(2 * 1024 * 1024 + 10))).status).toBe(413);

    const fc = await app.request(`/v1/forecast?line=chuoRapid&departure=${encodeURIComponent(iso(NOW.getTime() + 2 * H))}`);
    expect(fc.status).toBe(200);
    const f = (await fc.json()) as { line: string; source: string; modelVersion: string; thresholds: { minutes: number; p: number; observable: boolean; interval: number[] }[] };
    expect(f).toMatchObject({ line: "chuoRapid", source: "model", modelVersion: "foundation-chronos-bolt-small-2026-12-15" });
    expect(f.thresholds.map((t) => [t.minutes, t.observable])).toEqual([[10, false], [15, true], [30, true]]);
    expect(f.thresholds[0]!.p).toBeGreaterThanOrEqual(f.thresholds[1]!.p);
    expect(f.thresholds[1]!.p).toBeGreaterThanOrEqual(f.thresholds[2]!.p);
  });

  it("commuter /v1/forecast: 200 from history alone, 404 with neither model nor history", async () => {
    const { app } = await setup({ history: true });
    const q = (line: string) => app.request(`/v1/forecast?line=${line}&departure=${encodeURIComponent(iso(NOW.getTime() + 2 * H))}`);
    const r = await q("chuoRapid");
    expect(r.status).toBe(200);
    expect((await r.json()) as object).toMatchObject({ source: "prior", modelVersion: "empirical-v1", drivers: [] });
    const none = await q("yamanote");
    expect(none.status).toBe(404);
    expect(((await none.json()) as { error: string }).error).toBe("unsupported_line");
    expect((await app.request(`/v1/forecast?line=chuoRapid&departure=${encodeURIComponent(iso(NOW.getTime() + 40 * H))}`)).status).toBe(400);
  });
});
