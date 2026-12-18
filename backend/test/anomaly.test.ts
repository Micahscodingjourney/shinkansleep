import { describe, expect, it } from "vitest";
import { evaluate, detectorRows, fitModel, simulateSeeds } from "../src/anomaly/backtest.js";
import { LineDetector } from "../src/anomaly/detector.js";
import { DwellStats, hourBand, mad, median, PRIOR_THRESHOLD_SEC, robustThreshold } from "../src/anomaly/dwell.js";
import { ANOMALY_MODEL, EMIT_P, fitLogistic, fuseProbability, sensorLogit, signalKind } from "../src/anomaly/model.js";
import { AnomalyService, DWELL_KV_KEY, type AnomalySignal } from "../src/anomaly/service.js";
import { type SimEvent, simulateLine } from "../src/anomaly/simulate.js";
import { MemoryKeyValueStore } from "../src/history/kv.js";
import { REPUTATION_KEY } from "../src/ai/crowd.js";
import { DryRunPusher } from "../src/push/dryrun.js";
import { PushScheduler } from "../src/push/scheduler.js";
import { MemoryReportStore } from "../src/reports/store.js";
import { InMemoryDeviceStore } from "../src/store/devices.js";
import type { LineStatus, LineStatusKind } from "../src/types.js";
import { quiet, status } from "./helpers.js";

const LINE = "metroGinza" as const;

function aggregatorWith(kind: LineStatusKind) {
  return { getAll: async () => ({ generatedAt: "", lines: [status(LINE, kind, kind === "delayed" ? 10 : null)] as LineStatus[] }) };
}

/** Drive the service through a synthetic snapshot sequence; returns every served signal with its minute. */
async function drive(events: SimEvent[], opts: { seed?: number; official?: LineStatusKind; reports?: MemoryReportStore; kv?: MemoryKeyValueStore } = {}) {
  const sim = simulateLine({ seed: opts.seed ?? 1, durationMin: 135, headwaySec: 180, events, line: LINE, nStations: 19 });
  let now = sim.start;
  const pushes: { kind: string; p: number }[] = [];
  const svc = new AnomalyService({
    aggregator: aggregatorWith(opts.official ?? "normal"),
    reports: opts.reports ?? null,
    kv: opts.kv ?? null,
    now: () => now,
    logger: quiet,
    pushSignal: async (_line, s) => {
      pushes.push(s);
      return 1;
    },
  });
  await svc.init();
  const fired: { min: number; signal: AnomalySignal }[] = [];
  for (const snap of sim.snapshots) {
    now = snap.t;
    await svc.onSnapshots([snap]);
    const s = svc.latest(LINE).signal;
    if (s) fired.push({ min: (snap.t - sim.start) / 60_000, signal: s });
  }
  return { fired, pushes, svc, sim, advance: (ms: number) => (now += ms) };
}

describe("robust dwell statistics", () => {
  it("median, MAD and the k·MAD threshold with floors", () => {
    expect(median([5, 1, 3])).toBe(3);
    expect(median([1, 2, 3, 4])).toBe(2.5);
    expect(mad([1, 2, 3, 4, 100])).toBe(1);
    // median 60, MAD 0 → floored at median + 90 and at least 150 s
    expect(robustThreshold([60, 60, 60, 60, 60, 60, 60, 60], 3)).toBe(150);
    // median 120, MAD 30 → 120 + 3 · 1.4826 · 30
    expect(robustThreshold([90, 120, 150, 90, 120, 150, 120, 120, 120], 3)).toBe(210); // MAD 0 → median + 90
    expect(robustThreshold([60, 120, 180, 60, 120, 180, 120, 240, 120], 3)).toBeCloseTo(120 + 3 * 1.4826 * 60, 5);
  });

  it("uses the hour band, then all bands, then the cold-start prior", () => {
    const s = new DwellStats(3);
    const peak = Date.parse("2026-12-14T08:00:00+09:00");
    const day = Date.parse("2026-12-14T12:00:00+09:00");
    expect(hourBand(peak)).toBe(1);
    expect(hourBand(day)).toBe(2);
    expect(s.threshold("x", peak, true)).toMatchObject({ source: "prior", thresholdSec: PRIOR_THRESHOLD_SEC.atStation });
    expect(s.threshold("x", peak, false).thresholdSec).toBe(PRIOR_THRESHOLD_SEC.between);
    for (let i = 0; i < 8; i++) s.record("x", peak, 60);
    expect(s.threshold("x", peak, true).source).toBe("band");
    expect(s.threshold("x", day, true).source).toBe("all");
    s.record("x", peak, 99_999); // outage-length durations are not learned
    const round = new DwellStats(3);
    round.load(JSON.parse(JSON.stringify(s.toJSON())));
    expect(round.threshold("x", peak, true)).toEqual(s.threshold("x", peak, true));
  });
});

describe("logistic combiner", () => {
  it("fits a weighted ridge logistic regression", () => {
    const x: number[][] = [];
    const y: number[] = [];
    for (let i = 0; i < 400; i++) {
      const v = (i % 40) / 10;
      x.push([v]);
      y.push(v > 2 ? 1 : 0);
    }
    const [b0, b1] = fitLogistic(x, y, y.map(() => 1), 0.1);
    expect(b1!).toBeGreaterThan(2);
    expect(-b0! / b1!).toBeGreaterThan(1.8);
    expect(-b0! / b1!).toBeLessThan(2.3);
  });

  it("is monotone in the evidence and adds the crowd's log-odds", () => {
    const base = { stall: 0, nStalled: 0, gap: 0 };
    expect(fuseProbability(sensorLogit(base), 0)).toBeLessThan(0.01);
    expect(sensorLogit({ ...base, stall: 1 })).toBeGreaterThanOrEqual(sensorLogit(base));
    expect(sensorLogit({ ...base, gap: 1 })).toBeGreaterThan(sensorLogit(base));
    const z = sensorLogit({ stall: 1, nStalled: 3, gap: 1.2 });
    expect(fuseProbability(z, 2.5)).toBeGreaterThan(fuseProbability(z, 0));
    expect(fuseProbability(z, -2.5)).toBeLessThan(fuseProbability(z, 0));
    // The crowd alone (clamped at ±2.5) can never reach the emit threshold.
    expect(fuseProbability(sensorLogit(base), 2.5)).toBeLessThan(EMIT_P);
    expect(signalKind({ stall: 0.5 })).toBe("stalled");
    expect(signalKind({ stall: 0.1 })).toBe("gap");
    expect(ANOMALY_MODEL.stall).toBeGreaterThanOrEqual(0);
    expect(ANOMALY_MODEL.nStalled).toBeGreaterThanOrEqual(0);
    expect(ANOMALY_MODEL.gap).toBeGreaterThanOrEqual(0);
  });

  it("refits to the committed coefficients on the documented seeds (small sample, same signs)", () => {
    const runs = simulateSeeds(Array.from({ length: 24 }, (_, i) => i + 1));
    const m = fitModel(runs.flatMap((r, i) => detectorRows(r, i, ANOMALY_MODEL.k)), ANOMALY_MODEL.k);
    expect(m.gap).toBeGreaterThan(0);
    expect(m.stall).toBeGreaterThanOrEqual(0);
    expect(m.nStalled).toBeGreaterThanOrEqual(0);
    const res = evaluate(runs.map((run, i) => ({ run, rows: detectorRows(run, i, ANOMALY_MODEL.k) })), ANOMALY_MODEL);
    expect(res.events).toBeGreaterThan(0);
    expect(res.ece).toBeLessThan(0.02);
  });
});

describe("early trouble detection on synthetic snapshot sequences", () => {
  it("a stalled train: 'stalled' signal within minutes, labelled unofficial, one push", async () => {
    for (const seed of [1, 2, 3]) {
      const { fired, pushes } = await drive([{ kind: "stall", atMin: 100, durationMin: 25, dir: 1 }], { seed });
      expect(fired.filter((f) => f.min < 100), `seed ${seed}: before the stall`).toEqual([]);
      const first = fired[0]!;
      expect(first.min, `seed ${seed}`).toBeLessThan(116);
      expect(first.signal).toMatchObject({ kind: "stalled", label: "unofficial" });
      expect(first.signal.p).toBeGreaterThanOrEqual(0.7);
      expect(first.signal.sinceMin).toBeGreaterThanOrEqual(5);
      expect(first.signal.segment.from).toMatch(/^sim-\d+$/);
      expect(first.signal.evidence[0]).toMatch(/^Train \d+ has not moved (between sim-\d+ and sim-\d+|at sim-\d+) for \d+ min \(usually about \d+ min\)\.$/);
      expect(first.signal.evidence.at(-1)).toBe("The official status still says normal service.");
      expect(pushes.length, `seed ${seed}`).toBeGreaterThanOrEqual(1);
      expect(pushes.length).toBeLessThanOrEqual(2); // 20-min cooldown over a 25-min stall
      expect(pushes[0]).toEqual({ kind: "stalled", p: first.signal.p });
    }
  });

  it("a headway gap (trains held at the origin): 'gap' signal", async () => {
    for (const seed of [1, 2, 3]) {
      const { fired } = await drive([{ kind: "hold", atMin: 100, durationMin: 30, dir: -1 }], { seed });
      expect(fired.filter((f) => f.min < 100)).toEqual([]);
      const gap = fired.find((f) => f.signal.kind === "gap");
      expect(gap, `seed ${seed}`).toBeDefined();
      expect(gap!.signal.evidence[0]).toMatch(/^No train has reached .+ for \d+ min \(usual gap \d+ min\)\.$/);
      expect(gap!.signal.sinceMin).toBeGreaterThanOrEqual(10);
    }
  });

  it("normal long dwells at a busy station: no signal", async () => {
    for (const seed of [1, 2, 3]) {
      const busy: SimEvent[] = [0, 1, 2, 3].map((i) => ({ kind: "busyDwell", atMin: 95 + i * 10, durationSec: 240, dir: i % 2 ? 1 : -1, station: 6 }));
      const { fired, pushes } = await drive(busy, { seed });
      expect(fired, `seed ${seed}`).toEqual([]);
      expect(pushes).toEqual([]);
    }
  });

  it("stays silent when the official status already reports the trouble", async () => {
    const { fired, pushes } = await drive([{ kind: "stall", atMin: 100, durationMin: 25, dir: 1 }], { official: "delayed" });
    expect(fired).toEqual([]);
    expect(pushes).toEqual([]);
  });

  it("serves null once the snapshots stop (stale)", async () => {
    const { svc, fired, advance } = await drive([{ kind: "stall", atMin: 100, durationMin: 40, dir: 1 }]);
    expect(fired.length).toBeGreaterThan(0);
    expect(svc.latest(LINE).signal).not.toBeNull();
    advance(4 * 60_000);
    expect(svc.latest(LINE).signal).toBeNull();
    expect(svc.latest("yamanote")).toMatchObject({ line: "yamanote", signal: null });
  });

  it("rider reports raise P (reliability-weighted log-odds), and learned dwell stats persist in kv", async () => {
    const kv = new MemoryKeyValueStore();
    const without = await drive([{ kind: "stall", atMin: 100, durationMin: 25, dir: 1 }], { kv });
    expect(Object.keys((await kv.get<Record<string, unknown>>(DWELL_KV_KEY)) ?? {}).length).toBeGreaterThan(10);

    const reports = new MemoryReportStore();
    const start = without.sim.start;
    // Three established, reliable reporters say "not moving" from minute 104 on.
    await kv.put(REPUTATION_KEY, { scoredThrough: null, reporters: { a: [9, 0], b: [9, 0], c: [9, 0] } });
    for (const [i, r] of ["a", "b", "c"].entries()) {
      await reports.add({ id: `r${i}`, receivedAt: new Date(start + (104 + i) * 60_000).toISOString(), line: LINE, kind: "not_moving", station: null, deviceHash: r });
    }
    const kv2 = new MemoryKeyValueStore();
    await kv2.put(REPUTATION_KEY, { scoredThrough: null, reporters: { a: [9, 0], b: [9, 0], c: [9, 0] } });
    const trusted = await drive([{ kind: "stall", atMin: 100, durationMin: 25, dir: 1 }], { reports, kv: kv2 });
    expect(trusted.fired[0]!.min).toBeLessThan(without.fired[0]!.min);
    expect(trusted.fired[0]!.signal.evidence).toContain("Riders report problems on this line (unconfirmed).");
  });

  it("ignores snapshots across a poll outage (no false stalls after the feed returns)", async () => {
    const { fired } = await drive([{ kind: "feedGap", atMin: 100, durationMin: 8 }]);
    expect(fired).toEqual([]);
  });

  it("detector: passages and headways, gaps only where a train is still coming", () => {
    const sim = simulateLine({ seed: 9, durationMin: 60, headwaySec: 180, line: LINE, nStations: 12 });
    const det = new LineDetector(sim.shape, new DwellStats(ANOMALY_MODEL.k));
    for (const s of sim.snapshots) det.ingest(s);
    for (const f of det.features()) {
      expect(f.gap).toBeLessThan(1.2);
      if (f.worstGap) expect(f.worstGap.upstream.dir).toBe(f.dir);
    }
  });
});

describe("PushScheduler.pushSignal", () => {
  it("wakes only devices watching the line around their wake time, with the official status and the signal", async () => {
    const now = Date.parse("2026-12-14T21:30:00Z");
    const store = new InMemoryDeviceStore();
    const pusher = new DryRunPusher(quiet);
    const sched = new PushScheduler(store, aggregatorWith("normal"), pusher, { now: () => new Date(now), logger: quiet });
    const iso = (ms: number) => new Date(ms).toISOString();
    await store.upsert({ apnsToken: "aa".repeat(32), updatedAt: iso(now), plans: [{ planId: "1", line: LINE, normalWakeAt: iso(now + 30 * 60_000) }] });
    await store.upsert({ apnsToken: "bb".repeat(32), updatedAt: iso(now), plans: [{ planId: "2", line: "yamanote", normalWakeAt: iso(now + 30 * 60_000) }] });
    await store.upsert({ apnsToken: "cc".repeat(32), updatedAt: iso(now), plans: [{ planId: "3", line: LINE, normalWakeAt: iso(now + 5 * 3_600_000) }] });
    expect(await sched.pushSignal(LINE, { kind: "stalled", p: 0.82 })).toBe(1);
    expect(pusher.sent).toHaveLength(1);
    expect(pusher.sent[0]!.token).toBe("aa".repeat(32));
    expect(pusher.sent[0]!.payload).toEqual({ aps: { "content-available": 1 }, shinkansleep: { line: LINE, kind: "normal", delayMinutes: null, signal: { kind: "stalled", p: 0.82 } } });
  });
});
