import { appendFile, mkdtemp, readFile, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import pg from "pg";
import { positionRetentionDays } from "../src/history/postgres.js";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { PostgresHistoryStore } from "../src/history/postgres.js";
import { type HistoryStore, MemoryHistoryStore } from "../src/history/store.js";
import type { HistoryRecord } from "../src/history/types.js";
import { MemoryReportStore, PostgresReportStore, type ReportStore } from "../src/reports/store.js";
import { at, lineObs, noticeObs, T0, trainObs, weatherObs } from "./historyFixtures.js";

const quiet = { log: () => {}, warn: () => {}, error: () => {} };
const range = (fromMin: number, toMin: number) => ({ from: new Date(T0 + fromMin * 60_000), to: new Date(T0 + toMin * 60_000) });

/** Behaviour every HistoryStore must have. `make` returns an empty, initialized store. */
function contract(name: string, make: () => Promise<HistoryStore>, skip = false) {
  describe.skipIf(skip)(`HistoryStore contract: ${name}`, () => {
    it("queries lines by time range (from inclusive, to exclusive), line and limit, oldest first", async () => {
      const s = await make();
      await s.appendLines([lineObs(10, "tohoku", "delayed", 20), lineObs(0, "tohoku"), lineObs(0, "tokaido")]);
      await s.appendLines([lineObs(20, "tohoku", "normal")]);
      const all = await s.queryLines({ ...range(0, 20), limit: 100 });
      expect(all.map((r) => [r.observedAt, r.line])).toEqual([[at(0), "tohoku"], [at(0), "tokaido"], [at(10), "tohoku"]]);
      const tohoku = await s.queryLines({ ...range(0, 30), line: "tohoku", limit: 100 });
      expect(tohoku.map((r) => r.observedAt)).toEqual([at(0), at(10), at(20)]);
      expect(tohoku[1]).toEqual(lineObs(10, "tohoku", "delayed", 20));
      expect(await s.queryLines({ ...range(0, 30), line: "tohoku", limit: 2 })).toHaveLength(2);
      await s.close();
    });

    it("stores and filters trains, weather (by covered line) and notices", async () => {
      const s = await make();
      await s.appendTrains([trainObs(0, "tokaido", "1", 0), trainObs(5, "sanyo", "1", 4)]);
      await s.appendWeather([weatherObs(0, "nagoya", ["tokaido"]), weatherObs(0, "sapporo", ["hokkaido"], true)]);
      await s.appendNotices([noticeObs(0, "tokaido", "Delays due to heavy rain")]);
      expect(await s.queryTrains({ ...range(0, 60), line: "sanyo", limit: 10 })).toEqual([trainObs(5, "sanyo", "1", 4)]);
      expect(await s.queryWeather({ ...range(0, 60), line: "tokaido", limit: 10 })).toEqual([weatherObs(0, "nagoya", ["tokaido"])]);
      const missing = await s.queryWeather({ ...range(0, 60), line: "hokkaido", limit: 10 });
      expect(missing).toEqual([weatherObs(0, "sapporo", ["hokkaido"], true)]);
      expect(await s.queryNotices({ ...range(0, 60), limit: 10 })).toEqual([noticeObs(0, "tokaido", "Delays due to heavy rain")]);
      await s.close();
    });

    it("stores and queries train positions (wave 2 hook)", async () => {
      const s = await make();
      const pos = (min: number, line: "yamanote" | "tokaido", trainId: string) => ({
        observedAt: at(min), line, source: "test", trainId, direction: "down" as const, fromStation: "A", toStation: null, delayMinutes: 3,
      });
      await s.appendPositions!([pos(0, "yamanote", "1"), pos(1, "tokaido", "2"), pos(2, "yamanote", "3")]);
      expect((await s.queryPositions!({ ...range(0, 60), line: "yamanote", limit: 10 })).map((p) => p.trainId)).toEqual(["1", "3"]);
      expect(await s.queryPositions!({ ...range(1, 2), limit: 10 })).toEqual([pos(1, "tokaido", "2")]);
      await s.close();
    });

    it("latestLines returns the newest row per line", async () => {
      const s = await make();
      await s.appendLines([lineObs(0, "tohoku"), lineObs(5, "tohoku", "delayed", 30), lineObs(1, "akita")]);
      const latest = (await s.latestLines()).sort((a, b) => a.line.localeCompare(b.line));
      expect(latest.map((r) => [r.line, r.kind])).toEqual([["akita", "normal"], ["tohoku", "delayed"]]);
      await s.close();
    });

    it("iterate streams every table in time order, in small batches", async () => {
      const s = await make();
      await s.appendLines(Array.from({ length: 7 }, (_, i) => lineObs(i, "joetsu")));
      await s.appendTrains([trainObs(1, "tokaido", "3", 2)]);
      await s.appendWeather([weatherObs(2, "niigata", ["joetsu"])]);
      await s.appendNotices([noticeObs(3, "joetsu", "Snow")]);
      const out: HistoryRecord[] = [];
      for await (const r of s.iterate(range(0, 60), { batchSize: 2 })) out.push(r);
      expect(out.map((r) => r.type)).toEqual([...Array(7).fill("line"), "train", "weather", "notice"]);
      expect(out.slice(0, 7).map((r) => r.row.observedAt)).toEqual(Array.from({ length: 7 }, (_, i) => at(i)));
      const onlyTrains: HistoryRecord[] = [];
      for await (const r of s.iterate(range(0, 60), { types: ["train"] })) onlyTrains.push(r);
      expect(onlyTrains).toEqual([{ type: "train", row: trainObs(1, "tokaido", "3", 2) }]);
      await s.close();
    });
  });
}

function reportContract(name: string, make: () => Promise<{ store: ReportStore; close(): Promise<void> }>, skip = false) {
  describe.skipIf(skip)(`ReportStore contract: ${name}`, () => {
    it("adds, lists by range/line, finds recent duplicates", async () => {
      const { store: s, close } = await make();
      const base = { station: null, deviceHash: "d1" };
      await s.add({ id: "00000000-0000-4000-8000-000000000001", receivedAt: at(0), line: "tohoku", kind: "slow", ...base });
      await s.add({ id: "00000000-0000-4000-8000-000000000002", receivedAt: at(5), line: "tokaido", kind: "crowded", ...base, station: "Nagoya" });
      expect((await s.list({ ...range(0, 10) })).map((r) => r.line)).toEqual(["tohoku", "tokaido"]);
      expect((await s.list({ ...range(0, 10), line: "tokaido" }))[0]).toMatchObject({ station: "Nagoya", kind: "crowded" });
      expect(await s.findRecent("d1", "tohoku", "slow", new Date(T0))).toMatchObject({ receivedAt: at(0) });
      expect(await s.findRecent("d1", "tohoku", "slow", new Date(T0 + 60_000))).toBeNull();
      expect(await s.findRecent("d2", "tohoku", "slow", new Date(T0))).toBeNull();
      await close();
    });
  });
}

contract("memory", async () => new MemoryHistoryStore());
reportContract("memory", async () => ({ store: new MemoryReportStore(), close: async () => {} }));

describe("MemoryHistoryStore", () => {
  it("is a bounded ring buffer (oldest rows dropped)", async () => {
    const s = new MemoryHistoryStore({ capacity: 3 });
    await s.appendLines([0, 1, 2, 3, 4].map((m) => lineObs(m, "tohoku")));
    expect((await s.queryLines({ ...range(0, 60), limit: 100 })).map((r) => r.observedAt)).toEqual([at(2), at(3), at(4)]);
  });

  it("returns copies, so callers cannot mutate stored rows", async () => {
    const s = new MemoryHistoryStore();
    await s.appendLines([lineObs(0, "tohoku")]);
    (await s.queryLines({ ...range(0, 60), limit: 1 }))[0]!.kind = "suspended";
    expect((await s.queryLines({ ...range(0, 60), limit: 1 }))[0]!.kind).toBe("normal");
  });

  it("persists to a JSONL file and reloads it on init", async () => {
    const dir = await mkdtemp(join(tmpdir(), "shk-history-"));
    try {
      const file = join(dir, "sub", "history.jsonl");
      const a = new MemoryHistoryStore({ file });
      await a.init();
      expect(a.kind).toBe("file");
      await a.appendLines([lineObs(0, "tohoku")]);
      await a.appendWeather([weatherObs(0, "sendai", ["tohoku"])]);
      await a.close();
      const text = await readFile(file, "utf8");
      expect(text.trim().split("\n").map((l) => JSON.parse(l).t)).toEqual(["line", "weather"]);
      await appendFile(file, "not json\n");
      const b = new MemoryHistoryStore({ file, logger: quiet });
      await b.init();
      expect(await b.queryLines({ ...range(0, 60), limit: 10 })).toEqual([lineObs(0, "tohoku")]);
      expect(await b.queryWeather({ ...range(0, 60), limit: 10 })).toHaveLength(1);
    } finally {
      await rm(dir, { recursive: true, force: true });
    }
  });
});

// Postgres: only with TEST_DATABASE_URL (a throwaway database; tables are truncated).
const PG_URL = process.env.TEST_DATABASE_URL;
describe.skipIf(!PG_URL)("PostgresHistoryStore", () => {
  let pool: pg.Pool;
  beforeAll(async () => {
    pool = new pg.Pool({ connectionString: PG_URL });
  });
  afterAll(async () => {
    await pool?.end();
  });

  it("migrations are idempotent", async () => {
    const s = new PostgresHistoryStore(pool, quiet);
    await s.init();
    await s.init();
    const v = await pool.query("SELECT count(*)::int AS n FROM schema_migrations");
    expect(v.rows[0].n).toBeGreaterThanOrEqual(1);
  });

  it("every table has row level security (Supabase exposes `public` over REST)", async () => {
    await new PostgresHistoryStore(pool, quiet).init();
    const open = await pool.query(
      "SELECT relname FROM pg_class WHERE relnamespace = 'public'::regnamespace AND relkind IN ('r', 'p') AND NOT relrowsecurity",
    );
    expect(open.rows).toEqual([]);
  });
});

async function freshPg(): Promise<PostgresHistoryStore> {
  const pool = new pg.Pool({ connectionString: PG_URL });
  const s = new PostgresHistoryStore(pool, quiet);
  await s.init();
  await pool.query("TRUNCATE line_observations, train_observations, weather_observations, notice_observations, crowd_reports, train_positions");
  // close() must end this test-owned pool too.
  const close = s.close.bind(s);
  s.close = async () => {
    await close();
    await pool.end();
  };
  return s;
}
contract("postgres", freshPg, !PG_URL);
reportContract(
  "postgres",
  async () => {
    const s = await freshPg();
    return { store: new PostgresReportStore(s.pool), close: () => s.close() };
  },
  !PG_URL,
);

describe("positionRetentionDays", () => {
  it("defaults to 7 and clamps to 1-90", () => {
    expect(positionRetentionDays({})).toBe(7);
    expect(positionRetentionDays({ POSITIONS_RETENTION_DAYS: "30" })).toBe(30);
    expect(positionRetentionDays({ POSITIONS_RETENTION_DAYS: "500" })).toBe(90);
    expect(positionRetentionDays({ POSITIONS_RETENTION_DAYS: "0" })).toBe(7);
    expect(positionRetentionDays({ POSITIONS_RETENTION_DAYS: "x" })).toBe(7);
  });
});
