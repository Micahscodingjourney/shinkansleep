import { describe, expect, it } from "vitest";
import { CROWD_CLAMP, type CrowdReport, fuseCrowd, reliability, type ReporterReputation, ReputationStore, scoreReports, toFusionReport } from "../../src/ai/crowd.js";
import { MemoryKeyValueStore } from "../../src/history/kv.js";
import { lineObs, T0 } from "../historyFixtures.js";

const NOW = new Date(T0 + 60 * 60_000);
const ago = (min: number) => new Date(NOW.getTime() - min * 60_000);
const report = (reporter: string, kind: CrowdReport["kind"], minAgo = 1, line: CrowdReport["line"] = "tokaido"): CrowdReport => ({ reporter, kind, observedAt: ago(minAgo), line });
const reliable = (ids: string[]) => new Map<string, ReporterReputation>(ids.map((id) => [id, { reporter: id, agree: 9, disagree: 1 }]));
const normal = { line: "tokaido" as const, kind: "normal" as const };

describe("crowd fusion", () => {
  it("maps stored report kinds", () => {
    const base = { id: "x", receivedAt: NOW.toISOString(), line: "tokaido" as const, station: null, deviceHash: "d" };
    expect(toFusionReport({ ...base, kind: "not_moving" })?.kind).toBe("stopped");
    expect(toFusionReport({ ...base, kind: "slow" })?.kind).toBe("delayed");
    expect(toFusionReport({ ...base, kind: "resumed" })?.kind).toBe("normal");
    expect(toFusionReport({ ...base, kind: "crowded" })).toBeNull();
  });

  it("a burst of 20 new reporters cannot raise a badge, and crowd influence is clamped", () => {
    const spam = Array.from({ length: 20 }, (_, i) => report(`new-${i}`, "stopped"));
    const b = fuseCrowd(normal, 0.03, spam, new Map(), NOW);
    expect(b.badge).toBe("none");
    expect(Math.abs(b.crowdLogOdds)).toBeLessThanOrEqual(CROWD_CLAMP);
    expect(b.effectiveReporters).toBe(0);
  });

  it("three reliable reporters raise a badge within a minute", () => {
    const ids = ["a", "b", "c"];
    const b = fuseCrowd(normal, 0.03, ids.map((id) => report(id, "delayed", 1)), reliable(ids), NOW, { attested: () => true });
    expect(b.badge).toBe("riders_report_delays");
    expect(b.pDisrupted).toBeGreaterThan(b.officialPrior);
  });

  it("riders reporting normal during an official delay produce riders_report_normal", () => {
    const ids = ["a", "b", "c", "d"];
    const b = fuseCrowd({ line: "tokaido", kind: "delayed" }, null, ids.map((id) => report(id, "normal")), reliable(ids), NOW, { attested: () => true });
    expect(b.badge).toBe("riders_report_normal");
  });

  it("posterior is monotone in the number of agreeing reports and ignores old or other-line reports", () => {
    const ids = Array.from({ length: 8 }, (_, i) => `r${i}`);
    let prev = 0;
    for (let n = 0; n <= ids.length; n++) {
      const p = fuseCrowd(normal, 0.03, ids.slice(0, n).map((id) => report(id, "delayed")), reliable(ids), NOW).pDisrupted;
      expect(p).toBeGreaterThanOrEqual(prev);
      prev = p;
    }
    const stale = fuseCrowd(normal, 0.03, [report("a", "stopped", 60), report("b", "stopped", 1, "sanyo")], reliable(["a", "b"]), NOW);
    expect(stale.crowdLogOdds).toBe(0);
  });

  it("one vote per reporter: repeats do not add up", () => {
    const one = fuseCrowd(normal, 0.03, [report("a", "stopped")], reliable(["a"]), NOW);
    const many = fuseCrowd(normal, 0.03, Array.from({ length: 10 }, (_, i) => report("a", "stopped", 1 + i * 0.1)), reliable(["a"]), NOW);
    expect(many.crowdLogOdds).toBeCloseTo(one.crowdLogOdds, 2);
  });

  it("mutes reporters with a bad track record", () => {
    expect(reliability({ reporter: "x", agree: 0, disagree: 12 })).toBe(0);
    expect(reliability(undefined)).toBe(0.5);
  });

  it("scores reports against the settled official status and persists reputation", async () => {
    const rows = new Map([["tokaido" as const, [lineObs(0, "tokaido", "delayed", 20), lineObs(30, "tokaido"), lineObs(90, "tokaido")]]]);
    const rep = new Map<string, ReporterReputation>();
    const at = (min: number) => new Date(T0 + min * 60_000);
    const res = scoreReports(
      [
        { reporter: "good", kind: "delayed", observedAt: at(5), line: "tokaido" },
        { reporter: "bad", kind: "stopped", observedAt: at(60), line: "tokaido" },
      ],
      rows,
      rep,
    );
    expect(res.scored).toBe(2);
    expect(rep.get("good")).toMatchObject({ agree: 1, disagree: 0 });
    expect(rep.get("bad")).toMatchObject({ agree: 0, disagree: 1 });
    const store = new ReputationStore(new MemoryKeyValueStore());
    await store.save(rep, at(100).toISOString());
    const fresh = new ReputationStore((store as unknown as { kv: MemoryKeyValueStore }).kv);
    const loaded = await fresh.load();
    expect(loaded.scoredThrough).toBe(at(100).toISOString());
    expect(loaded.map.get("good")).toMatchObject({ agree: 1 });
  });
});
