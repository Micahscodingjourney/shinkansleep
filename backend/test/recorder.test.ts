import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import type { Snapshot } from "../src/aggregator.js";
import { HistoryRecorder } from "../src/history/recorder.js";
import { MemoryHistoryStore } from "../src/history/store.js";
import type { WeatherObservation } from "../src/history/types.js";
import { JrCentralProvider, parseJrCentralTrains } from "../src/providers/jrcentral.js";
import type { TrainDelay, TrainSnapshot } from "../src/providers/types.js";
import type { LineStatus } from "../src/types.js";
import type { WeatherSource } from "../src/weather/openMeteo.js";

const quiet = { log: () => {}, warn: () => {} };
const T0 = Date.parse("2026-12-15T06:00:00.000Z");
const ALL = { from: new Date(T0 - 1), to: new Date(T0 + 10 * 24 * 3_600_000) };

function harness(opts: { weather?: WeatherSource; trains?: () => TrainSnapshot | null; heartbeatMs?: number } = {}) {
  let t = T0;
  let lines: LineStatus[] = [];
  let failStatus = false;
  const store = new MemoryHistoryStore();
  const aggregator = {
    async getAll(): Promise<Snapshot> {
      if (failStatus) throw new Error("aggregator down");
      return { generatedAt: new Date(t).toISOString(), lines };
    },
  };
  const recorder = new HistoryRecorder(store, aggregator, {
    // These tests cover store-on-change (HISTORY_LINE_HEARTBEAT_MS=1 h); the every-pass default is tested below.
    heartbeatMs: opts.heartbeatMs ?? 60 * 60_000,
    now: () => new Date(t),
    logger: quiet,
    weather: opts.weather ?? null,
    trainSources: opts.trains ? [{ latestTrains: opts.trains }] : [],
  });
  return {
    store,
    recorder,
    setLines(l: LineStatus[]) { lines = l; },
    advance(min: number) { t += min * 60_000; },
    failStatus(v: boolean) { failStatus = v; },
    get now() { return t; },
  };
}

const st = (line: LineStatus["line"], kind: LineStatus["kind"], delayMinutes: number | null, message: string | null, fetchedAt = "2026-12-15T05:59:00.000Z"): LineStatus =>
  ({ line, kind, delayMinutes, message, source: "jrcentral", fetchedAt });

describe("HistoryRecorder: line statuses", () => {
  it("stores the first pass, skips unchanged passes, stores transitions", async () => {
    const h = harness();
    h.setLines([st("tokaido", "normal", null, "Operating normally. 70 trains running; typical delay 0 min"), st("tohoku", "normal", null, "Normal")]);
    expect((await h.recorder.runOnce()).lines).toBe(2);

    // Same status, different fetchedAt and train count in the text → not a change.
    h.advance(5);
    h.setLines([st("tokaido", "normal", null, "Operating normally. 71 trains running; typical delay 0 min", "2026-12-15T06:04:00.000Z"), st("tohoku", "normal", null, "Normal")]);
    expect((await h.recorder.runOnce()).lines).toBe(0);

    h.advance(5);
    h.setLines([st("tokaido", "delayed", 25, "Delays between Nagoya and Kyoto"), st("tohoku", "normal", null, "Normal")]);
    const r = await h.recorder.runOnce();
    expect(r.lines).toBe(1);

    const rows = await h.store.queryLines({ ...ALL, line: "tokaido", limit: 100 });
    expect(rows.map((x) => [x.kind, x.delayMinutes, x.reason])).toEqual([["normal", null, "change"], ["delayed", 25, "change"]]);
    expect(rows[1]!.observedAt).toBe(new Date(T0 + 10 * 60_000).toISOString());
  });

  it("writes a heartbeat row for unchanged lines after 60 min", async () => {
    const h = harness();
    h.setLines([st("tohoku", "normal", null, "Normal")]);
    await h.recorder.runOnce();
    for (let i = 0; i < 11; i++) {
      h.advance(5);
      expect((await h.recorder.runOnce()).lines).toBe(0);
    }
    h.advance(5); // 60 min after the stored row
    expect((await h.recorder.runOnce()).lines).toBe(1);
    const rows = await h.store.queryLines({ ...ALL, limit: 100 });
    expect(rows.map((r) => r.reason)).toEqual(["change", "heartbeat"]);
    h.advance(5);
    expect((await h.recorder.runOnce()).lines).toBe(0); // heartbeat resets the clock
  });

  it("resumes dedupe from the store after a restart", async () => {
    const h = harness();
    h.setLines([st("tohoku", "normal", null, "Normal")]);
    await h.recorder.runOnce();
    const restarted = new HistoryRecorder(h.store, { getAll: async () => ({ generatedAt: "", lines: [st("tohoku", "normal", null, "Normal")] }) }, {
      now: () => new Date(T0 + 5 * 60_000), logger: quiet, heartbeatMs: 60 * 60_000,
    });
    expect((await restarted.runOnce()).lines).toBe(0);
  });

  it("stores each distinct operator text once as a notice, ignoring number-only changes and unknowns", async () => {
    const h = harness();
    h.setLines([st("tokaido", "delayed", 20, "Delays due to heavy rain. 70 trains running"), st("akita", "unknown", null, "Status source temporarily unavailable")]);
    expect((await h.recorder.runOnce()).notices).toBe(1);
    h.advance(5);
    h.setLines([st("tokaido", "delayed", 30, "Delays due to heavy rain. 72 trains running")]);
    expect((await h.recorder.runOnce()).notices).toBe(0);
    h.advance(5);
    h.setLines([st("tokaido", "suspended", null, "Service suspended between Shizuoka and Hamamatsu due to heavy rain")]);
    expect((await h.recorder.runOnce()).notices).toBe(1);
    const notices = await h.store.queryNotices({ ...ALL, limit: 10 });
    expect(notices.map((n) => n.message)).toEqual([
      "Delays due to heavy rain. 70 trains running",
      "Service suspended between Shizuoka and Hamamatsu due to heavy rain",
    ]);
  });

  it("never throws: status failure is reported, other sources still recorded", async () => {
    const trains: TrainDelay[] = [{ line: "tokaido", operator: "jrcentral", trainType: "6", trainName: "Nozomi", trainNumber: "1", direction: "down", delayMinutes: 0, stationId: "1", stationName: "Tokyo", position: "at" }];
    const h = harness({ trains: () => ({ fetchedAt: new Date(T0).toISOString(), trains }) });
    h.failStatus(true);
    const r = await h.recorder.runOnce();
    expect(r.errors).toEqual(["status: aggregator down"]);
    expect(r.trains).toBe(1);
  });

  it("never throws when the store fails", async () => {
    const h = harness();
    h.setLines([st("tohoku", "normal", null, "Normal")]);
    h.store.appendLines = async () => { throw new Error("db down"); };
    const r = await h.recorder.runOnce();
    expect(r.errors).toEqual(["store lines: db down"]);
    // Not marked as stored, so the next pass retries it.
    h.store.appendLines = MemoryHistoryStore.prototype.appendLines.bind(h.store);
    expect((await h.recorder.runOnce()).lines).toBe(1);
  });

  it("shares one pass between concurrent callers", async () => {
    const h = harness();
    h.setLines([st("tohoku", "normal", null, "Normal")]);
    const [a, b] = await Promise.all([h.recorder.runOnce(), h.recorder.runOnce()]);
    expect(a).toBe(b);
    expect(await h.store.queryLines({ ...ALL, limit: 10 })).toHaveLength(1);
  });

  it("by default stores every line on every pass (change vs heartbeat), all 49 lines from the real aggregator", async () => {
    const { StatusAggregator } = await import("../src/aggregator.js");
    const { LINES } = await import("../src/types.js");
    let t = T0;
    const agg = new StatusAggregator([], { now: () => new Date(t), ttlMs: 0, logger: quiet });
    const store = new MemoryHistoryStore();
    const r = new HistoryRecorder(store, agg, { now: () => new Date(t), logger: quiet, intervalMs: 60_000 });
    expect(r.intervalMs).toBe(60_000);
    expect((await r.runOnce()).lines).toBe(LINES.length);
    t += 60_000;
    expect((await r.runOnce()).lines).toBe(LINES.length);
    const rows = await store.queryLines({ ...ALL, limit: 1000 });
    expect(rows).toHaveLength(2 * LINES.length);
    expect(new Set(rows.map((x) => x.line))).toEqual(new Set(LINES));
    // ODPT-only lines (subway, private) are in every pass too.
    expect(rows.filter((x) => x.line === "metroGinza" || x.line === "yokohamaBlue")).toHaveLength(4);
    expect(rows.slice(LINES.length).every((x) => x.reason === "heartbeat")).toBe(true);
  });

  it("records positions from position sources (wave 2 hook) and calls onPass", async () => {
    const store = new MemoryHistoryStore();
    const passes: number[] = [];
    const r = new HistoryRecorder(store, { getAll: async () => ({ generatedAt: "", lines: [] }) }, {
      now: () => new Date(T0), logger: quiet,
      positionSources: [{ name: "test", latestPositions: () => [{ line: "yamanote", source: "test", trainId: "1234G", direction: "unknown", fromStation: "Tokyo", toStation: "Kanda", delayMinutes: 2 }] }],
      onPass: (res) => { passes.push(res.positions); },
    });
    expect((await r.runOnce()).positions).toBe(1);
    expect(passes).toEqual([1]);
    expect(await store.queryPositions({ ...ALL, limit: 10 })).toMatchObject([{ line: "yamanote", trainId: "1234G", observedAt: new Date(T0).toISOString() }]);
  });

  it("clamps the interval to at least 60 s", () => {
    const r = new HistoryRecorder(new MemoryHistoryStore(), { getAll: async () => ({ generatedAt: "", lines: [] }) }, { intervalMs: 1000 });
    expect(r.intervalMs).toBe(60_000);
  });
});

describe("HistoryRecorder: trains", () => {
  const train = (number: string, delay: number, line: TrainDelay["line"] = "tokaido"): TrainDelay => ({
    line, operator: "jrcentral", trainType: "6", trainName: "Nozomi", trainNumber: number, direction: "down",
    delayMinutes: delay, stationId: "10", stationName: "Nagoya", position: "at",
  });

  it("stores new trains and delay/line changes; heartbeats after 30 min; ignores stale snapshots", async () => {
    let snap: TrainSnapshot | null = { fetchedAt: new Date(T0).toISOString(), trains: [train("1", 0), train("3", 2)] };
    const h = harness({ trains: () => snap });
    expect((await h.recorder.runOnce()).trains).toBe(2);

    h.advance(5);
    snap = { fetchedAt: new Date(h.now).toISOString(), trains: [train("1", 0), train("3", 6)] };
    expect((await h.recorder.runOnce()).trains).toBe(1); // only 3's delay changed

    h.advance(5);
    snap = { fetchedAt: new Date(h.now).toISOString(), trains: [train("1", 0, "sanyo"), train("3", 6)] };
    expect((await h.recorder.runOnce()).trains).toBe(1); // 1 crossed into Sanyō

    h.advance(30);
    snap = { fetchedAt: new Date(h.now).toISOString(), trains: [train("1", 0, "sanyo"), train("3", 6)] };
    const r = await h.recorder.runOnce();
    expect(r.trains).toBe(2);
    const rows = await h.store.queryTrains({ ...ALL, limit: 100 });
    expect(rows.slice(-2).map((x) => x.reason)).toEqual(["heartbeat", "heartbeat"]);
    expect(rows[0]).toMatchObject({ serviceDate: "2026-12-15", trainNumber: "1", direction: "down", operator: "jrcentral" });

    h.advance(15); // snapshot now 15 min old → provider failing → nothing recorded
    snap = { fetchedAt: new Date(h.now - 15 * 60_000).toISOString(), trains: [train("1", 40)] };
    expect((await h.recorder.runOnce()).trains).toBe(0);
  });

  it("JR Central exposes per-train delays without changing its statuses", async () => {
    const dir = new URL("./fixtures/jrcentral/", import.meta.url);
    const files: Record<string, string> = {};
    for (const f of ["service_status", "train_location_info", "suspension_info", "ti01_ja"]) {
      files[f] = readFileSync(new URL(`${f}.json`, dir), "utf8");
    }
    const fetchImpl = async (url: string) => {
      const name = url.split("/").pop()!.replace(".json", "");
      return new Response(files[name] ?? "{}", { status: files[name] ? 200 : 404 });
    };
    const p = new JrCentralProvider(fetchImpl, "https://example.test/", () => new Date(T0));
    expect(p.latestTrains()).toBeNull();
    const statuses = await p.fetchStatuses();
    expect(statuses.map((s) => s.line)).toContain("tokaido");
    const snap = p.latestTrains()!;
    expect(snap.fetchedAt).toBe(new Date(T0).toISOString());
    const direct = parseJrCentralTrains(JSON.parse(files.train_location_info!));
    expect(snap.trains).toEqual(direct);
    expect(direct.length).toBeGreaterThan(50);
    // Each train once; directions from the bound (even numbers up, odd numbers down).
    const keys = direct.map((t) => `${t.direction}:${t.trainType}:${t.trainNumber}`);
    expect(new Set(keys).size).toBe(keys.length);
    for (const t of direct) {
      expect(["up", "down"]).toContain(t.direction);
      expect(["tokaido", "sanyo", "kyushu"]).toContain(t.line);
      expect(typeof t.delayMinutes).toBe("number");
    }
    const nozomi76 = direct.find((t) => t.trainNumber === "76" && t.trainType === "6")!;
    expect(nozomi76).toMatchObject({ trainName: "Nozomi", direction: "up", position: "at", stationId: "2", stationName: "Shinagawa", line: "tokaido", delayMinutes: 0 });
  });
});

describe("HistoryRecorder: weather", () => {
  const w = (location: string, time: string | null): WeatherObservation => ({
    observedAt: "x", location, latitude: 0, longitude: 0, lines: ["tokaido"], weatherTime: time,
    temperatureC: time ? 5 : null, precipitationMm: null, snowfallCm: null, windSpeedKmh: null, windGustsKmh: null,
    weatherCode: null, missing: time === null, reason: "change",
  });

  it("fetches at most every 15 min and stores only new readings or missing transitions", async () => {
    let calls = 0;
    let next: WeatherObservation[] = [w("tokyo", "2026-12-15T06:00:00.000Z"), w("nagoya", null)];
    const h = harness({ weather: { fetchWeather: async () => (calls++, next) } });
    expect((await h.recorder.runOnce()).weather).toBe(2);
    h.advance(5);
    await h.recorder.runOnce();
    expect(calls).toBe(1);
    h.advance(10);
    expect((await h.recorder.runOnce()).weather).toBe(0); // same readings
    expect(calls).toBe(2);
    h.advance(15);
    next = [w("tokyo", "2026-12-15T06:30:00.000Z"), w("nagoya", "2026-12-15T06:30:00.000Z")];
    expect((await h.recorder.runOnce()).weather).toBe(2);
    const rows = await h.store.queryWeather({ ...ALL, limit: 10 });
    expect(rows.map((r) => [r.location, r.missing])).toEqual([["tokyo", false], ["nagoya", true], ["tokyo", false], ["nagoya", false]]);
    expect(rows[0]!.observedAt).toBe(new Date(T0).toISOString());
  });
});

describe("HeartbeatThinner", () => {
  it("keeps every change and at most one unchanged row per spacing and line", async () => {
    const { HeartbeatThinner } = await import("../src/history/types.js");
    const thin = new HeartbeatThinner(15 * 60_000);
    const row = (min: number, line: string, reason: "change" | "heartbeat") => ({ line: line as never, observedAt: new Date(T0 + min * 60_000).toISOString(), reason });
    const kept = [
      row(0, "tokaido", "change"), row(0, "yamanote", "change"),
      row(5, "tokaido", "heartbeat"), row(10, "tokaido", "heartbeat"), row(12, "tokaido", "change"),
      row(15, "tokaido", "heartbeat"), row(27, "tokaido", "heartbeat"), row(30, "yamanote", "heartbeat"),
    ].filter((r) => thin.keep(r)).map((r) => `${r.line}@${(Date.parse(r.observedAt) - T0) / 60_000}`);
    expect(kept).toEqual(["tokaido@0", "yamanote@0", "tokaido@12", "tokaido@27", "yamanote@30"]);
  });
});
