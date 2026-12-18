import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { Hono } from "hono";
import { describe, expect, it } from "vitest";
import { parseJrCentralTrains } from "../src/providers/jrcentral.js";
import type { TrainDelay, TrainSnapshot } from "../src/providers/types.js";
import { registerPositionRoutes } from "../src/positions/routes.js";
import {
  placeTrain,
  SHINKANSEN_POSITION_LINES,
  SHINKANSEN_POSITION_STATIONS,
  ShinkansenPositionService,
  shinkansenPositions,
} from "../src/positions/shinkansen.js";
import type { PositionsResponse } from "../src/positions/types.js";

const here = dirname(fileURLToPath(import.meta.url));
const location = JSON.parse(readFileSync(join(here, "fixtures/jrcentral/train_location_info.json"), "utf8")) as unknown;
const fetchedAt = "2026-12-18T00:00:00.000Z";
const now = new Date("2026-12-18T00:01:00.000Z");
const snap: TrainSnapshot = { fetchedAt, trains: parseJrCentralTrains(location) };

const train = (over: Partial<TrainDelay>): TrainDelay => ({
  line: "tokaido", operator: "jrcentral", trainType: "6", trainName: "Nozomi", trainNumber: "1",
  direction: "down", delayMinutes: 0, stationId: "1", stationName: "Tokyo", position: "at", ...over,
});

describe("Shinkansen station table mirrors the iOS StationCatalog", () => {
  it("has exactly the catalog's own-track sequence for Tōkaidō and Sanyō", () => {
    const swift = readFileSync(join(here, "../../ios/Shinkansleep/Core/StationCatalog.swift"), "utf8");
    const body = swift.slice(swift.indexOf("ownTrackSequences: [ShinkansenLine: [String]] = ["));
    for (const line of SHINKANSEN_POSITION_LINES) {
      const m = new RegExp(`\\.${line}:\\s*\\[([^\\]]*)\\]`).exec(body);
      expect(m, line).not.toBeNull();
      expect([...SHINKANSEN_POSITION_STATIONS[line]], line).toEqual([...m![1]!.matchAll(/"([^"]+)"/g)].map((x) => x[1]));
    }
  });
});

describe("placeTrain", () => {
  it("puts a down train between two stations on the segment ahead of it", () => {
    const [p] = placeTrain(train({ stationId: "1", position: "between" }), fetchedAt);
    expect(p).toMatchObject({ line: "tokaido", position: { fromStation: "tokyo", toStation: "shinagawa", direction: "ascending", trainNumber: "Nozomi 1" } });
  });

  it("puts an up train on the segment towards Tokyo", () => {
    const [p] = placeTrain(train({ direction: "up", stationId: "16", position: "between", delayMinutes: 3 }), fetchedAt);
    expect(p).toMatchObject({ line: "sanyo", position: { fromStation: "shin-kobe", toStation: "shin-osaka", direction: "descending", delaySec: 180 } });
  });

  it("assigns the Shin-Osaka → Shin-Kobe segment to Sanyō and shows a train at Shin-Osaka on both lines", () => {
    expect(placeTrain(train({ stationId: "15", position: "between" }), fetchedAt).map((p) => p.line)).toEqual(["sanyo"]);
    expect(placeTrain(train({ stationId: "15", position: "at" }), fetchedAt).map((p) => p.line).sort()).toEqual(["sanyo", "tokaido"]);
  });

  it("skips trains it cannot place", () => {
    expect(placeTrain(train({ stationId: "51" }), fetchedAt)).toEqual([]); // Kumamoto: not on these lines
    expect(placeTrain(train({ stationId: "30", position: "between" }), fetchedAt)).toEqual([]); // down past Hakata
    expect(placeTrain(train({ direction: "unknown", position: "between" }), fetchedAt)).toEqual([]);
  });
});

describe("shinkansenPositions on captured JR Central data", () => {
  it("places every Tōkaidō/Sanyō train on catalog stations", () => {
    for (const line of SHINKANSEN_POSITION_LINES) {
      const res = shinkansenPositions(line, snap, now);
      expect(res.source).toBe("jrcentral");
      expect(res.trains.length, line).toBeGreaterThan(10);
      const seq: readonly string[] = SHINKANSEN_POSITION_STATIONS[line];
      for (const t of res.trains) {
        expect(seq).toContain(t.fromStation);
        if (t.toStation) expect(Math.abs(seq.indexOf(t.toStation) - seq.indexOf(t.fromStation))).toBe(1);
        expect(t.direction).not.toBe("unknown");
      }
    }
  });

  it("serves no trains from a stale snapshot", () => {
    const res = shinkansenPositions("tokaido", snap, new Date(Date.parse(fetchedAt) + 10 * 60_000));
    expect(res.trains).toEqual([]);
    expect(shinkansenPositions("tokaido", null, now).trains).toEqual([]);
  });
});

describe("GET /v1/positions/:line with the Shinkansen source", () => {
  const app = new Hono();
  let refreshed = 0;
  const shinkansen = new ShinkansenPositionService({
    refresh: async () => {
      refreshed++;
      throw new Error("status fetch failed"); // still serves the cached list
    },
    source: { latestTrains: () => snap },
    now: () => now,
  });
  registerPositionRoutes(app, { positions: { supports: (_l: string): _l is never => false, positions: async () => null }, shinkansen });

  it("answers Tōkaidō from JR Central", async () => {
    const res = await app.request("/v1/positions/tokaido");
    expect(res.status).toBe(200);
    const body = (await res.json()) as PositionsResponse;
    expect(body.line).toBe("tokaido");
    expect(body.trains.length).toBeGreaterThan(10);
    expect(refreshed).toBe(1);
  });

  it("keeps 404 for lines without a feed (Tōhoku)", async () => {
    expect((await app.request("/v1/positions/tohoku")).status).toBe(404);
  });
});
