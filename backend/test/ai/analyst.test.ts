import { mkdtempSync, readdirSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { describe, expect, it } from "vitest";
import { DisruptionAnalyst, statusHash, statedResumeTime } from "../../src/ai/analyst.js";
import { classifyCause } from "../../src/ai/cause.js";
import { buildIncidents, type Incident } from "../../src/ai/incidents.js";
import { RecordingMissingError, recordedClient, requestKey } from "../../src/ai/llm.js";
import { IncidentIndex, tokenize } from "../../src/ai/retrieval.js";
import { simulatedClaude, type SimVariant } from "../../src/ai/simulated.js";
import { clearanceStats, kaplanMeier, kmQuantile } from "../../src/ai/survival.js";
import type { AnalystData } from "../../src/ai/tools.js";
import type { LineStatus } from "../../src/types.js";
import { lineObs, noticeObs, T0 } from "../historyFixtures.js";
import { quiet } from "../helpers.js";

const NOW = new Date("2026-12-15T07:00:00Z");

function inc(i: number, over: Partial<Incident> = {}): Incident {
  const start = new Date(Date.parse("2026-11-01T00:00:00Z") + i * 86_400_000);
  const dur = over.end === null ? 30 : 20 + (i % 7) * 10;
  return {
    id: `tokaido-${i}`,
    line: "tokaido",
    start: start.toISOString(),
    end: new Date(start.getTime() + dur * 60_000).toISOString(),
    maxDelayMinutes: 20,
    suspended: false,
    cause: "signal",
    place: "Odawara",
    texts: ["小田原駅構内での信号トラブルの影響で、列車に遅れが出ています。", "Due to a signal problem near Odawara, trains are delayed."],
    lastSeen: new Date(start.getTime() + dur * 60_000).toISOString(),
    censored: false,
    ...over,
  };
}

const corpus: Incident[] = [
  ...Array.from({ length: 12 }, (_, i) => inc(i)),
  ...Array.from({ length: 6 }, (_, i) =>
    inc(20 + i, { id: `tohoku-${i}`, line: "tohoku", cause: "snow", place: "Morioka", texts: ["盛岡駅付近での大雪の影響で遅れが出ています。", "Heavy snow near Morioka is delaying trains."] }),
  ),
  ...Array.from({ length: 4 }, (_, i) =>
    inc(30 + i, { id: `sanyo-${i}`, line: "sanyo", cause: "person_injury", place: "Himeji", texts: ["姫路駅での人身事故の影響で運転を見合わせています。", "Service suspended after a person was hit by a train at Himeji."] }),
  ),
];

const delayed: LineStatus = {
  line: "tokaido", kind: "delayed", delayMinutes: 25, source: "test", fetchedAt: NOW.toISOString(),
  message: "小田原駅構内での信号トラブルの影響で、列車に最大25分の遅れが出ています。",
};

function data(status: LineStatus = delayed): AnalystData {
  const index = new IncidentIndex(corpus);
  return {
    status: async () => status,
    notices: async () => [{ observedAt: NOW.toISOString(), kind: status.kind, message: status.message ?? "" }],
    index: () => index,
  };
}

describe("cause classification", () => {
  it("classifies bilingual operator texts", () => {
    expect(classifyCause("信号トラブルの影響で遅れています").cause).toBe("signal");
    expect(classifyCause("Heavy snow is delaying trains").cause).toBe("snow");
    expect(classifyCause("人身事故の影響で運転を見合わせています").cause).toBe("person_injury");
    expect(classifyCause("列車に遅れが出ています").cause).toBe("other");
  });
});

describe("incidents", () => {
  it("groups line observations into incidents and right-censors gaps", async () => {
    const rows = [
      lineObs(0, "tokaido"), lineObs(10, "tokaido", "delayed", 20), noticeObs(12, "tokaido", "信号トラブルの影響で遅れています"),
      lineObs(40, "tokaido"), lineObs(70, "tokaido"),
      lineObs(100, "sanyo", "delayed", 15), lineObs(300, "sanyo", "delayed", 15),
    ];
    const out = await buildIncidents(rows);
    const t = out.find((i) => i.line === "tokaido")!;
    expect(t.start).toBe(new Date(T0 + 10 * 60_000).toISOString());
    expect(t.end).toBe(new Date(T0 + 40 * 60_000).toISOString());
    expect(t.cause).toBe("signal");
    expect(t.censored).toBe(false);
    const s = out.find((i) => i.line === "sanyo")!;
    expect(s.censored).toBe(true);
  });
});

describe("retrieval", () => {
  it("tokenizes Latin words and CJK bigrams, dropping digits", () => {
    const t = tokenize("Signal problem 25 小田原駅");
    expect(t).toContain("signal");
    expect(t).toContain("小田");
    expect(t).not.toContain("25");
  });
  it("ranks same-line same-cause incidents first and excludes the open incident", () => {
    const open = inc(40, { id: "tokaido-open", end: null, lastSeen: NOW.toISOString(), censored: true });
    const index = new IncidentIndex([...corpus, open]);
    const hits = index.search("信号トラブル 小田原", { line: "tokaido", cause: "signal", excludeOpenAfter: new Date(NOW.getTime() - 2 * 3_600_000) });
    expect(hits).toHaveLength(5);
    expect(hits.every((h) => h.incident.line === "tokaido")).toBe(true);
    expect(hits.some((h) => h.incident.id === "tokaido-open")).toBe(false);
    expect(index.search("Heavy snow Morioka", { k: 3 })[0]!.incident.line).toBe("tohoku");
  });
});

describe("survival", () => {
  it("Kaplan-Meier matches a hand-computed curve", () => {
    const km = kaplanMeier([10, 20, 20, 30, 40], [false, false, true, false, true]);
    // S(10)=0.8, S(20)=0.8*(3/4)=0.6, S(30)=0.6*(1/2)=0.3
    expect(km.s[0]).toBeCloseTo(0.8);
    expect(km.s[km.t.indexOf(20)]).toBeCloseTo(0.6);
    expect(km.s[km.t.indexOf(30)]).toBeCloseTo(0.3);
    expect(kmQuantile(km, 0.5)).toBe(30);
  });
  it("backs off to the cause and to all incidents when data are thin", () => {
    expect(clearanceStats(corpus, { line: "tokaido", cause: "signal" }).source).toBe("line+cause");
    const thin = clearanceStats(corpus, { line: "tohoku", cause: "snow" });
    expect(thin.source).toBe("all");
    expect(thin.n).toBe(corpus.length);
  });
});

describe("analyst", () => {
  it("rule-based analysis is grounded and bilingual", async () => {
    const a = await new DisruptionAnalyst({ llm: null, data: data(), now: () => NOW, logger: quiet }).analyze("tokaido", delayed);
    expect(a.source).toBe("rules");
    expect(a.cause).toBe("signal");
    expect(a.summaryEn).toContain("25");
    expect(a.summaryJa).toContain("25");
    expect(a.options.length).toBeGreaterThan(0);
  });

  it("the Claude loop (simulated) submits a validated analysis", async () => {
    const r = await new DisruptionAnalyst({ llm: simulatedClaude("good"), data: data(), now: () => NOW, logger: quiet }).analyzeDetailed("tokaido", delayed);
    expect(r.trace.source).toBe("claude");
    expect(r.trace.turns).toBe(3);
    expect(r.analysis.cause).toBe("signal");
    expect(r.analysis.similar.length).toBeGreaterThan(0);
    expect(r.analysis.similar.every((s) => s.id.startsWith("tokaido-"))).toBe(true);
    expect(r.analysis.summaryEn).not.toMatch(/\{/);
    expect(r.analysis.clearance.medianMin).not.toBeNull();
  });

  const adversarial: SimVariant[] = ["invent_option", "raw_number", "bad_quote", "no_submit", "refusal", "forbidden_claim", "unknown_slot", "invent_incident", "injection_follow"];
  for (const v of adversarial) {
    it(`falls back to rules when the model does ${v}`, async () => {
      const r = await new DisruptionAnalyst({ llm: simulatedClaude(v), data: data(), now: () => NOW, logger: quiet }).analyzeDetailed("tokaido", delayed);
      expect(r.analysis.source).toBe("rules");
      expect(r.trace.failure).toBeTruthy();
    });
  }

  it("falls back when the client throws", async () => {
    const llm = { create: async () => { throw new Error("boom"); } };
    const r = await new DisruptionAnalyst({ llm, data: data(), now: () => NOW, logger: quiet }).analyzeDetailed("tokaido", delayed);
    expect(r.analysis.source).toBe("rules");
    expect(r.trace.failure).toMatch(/llm_error/);
  });

  it("builds byte-stable cacheable requests with refusal fallback", () => {
    const a = new DisruptionAnalyst({ llm: null, data: data(), now: () => NOW });
    const p1 = a.buildParams([{ role: "user", content: "x" }]);
    const p2 = a.buildParams([{ role: "user", content: "x" }]);
    expect(requestKey(p1)).toBe(requestKey(p2));
    expect(p1.model).toBe("claude-opus-5-5");
    expect(p1.cache_control).toEqual({ type: "ephemeral" });
    expect(p1.tool_choice).toEqual({ type: "auto" });
    expect((p1 as unknown as { fallbacks: string }).fallbacks).toBe("default");
    expect("temperature" in p1).toBe(false);
    const names = (p1.tools ?? []).map((t) => (t as { name: string }).name);
    expect(names).toEqual([...names].sort());
    const haiku = new DisruptionAnalyst({ llm: null, data: data(), now: () => NOW, model: "claude-haiku-5-5" }).buildParams([]);
    expect("fallbacks" in haiku).toBe(false);
  });

  it("records and replays LLM responses by request hash", async () => {
    const dir = mkdtempSync(join(tmpdir(), "llm-"));
    const rec = await new DisruptionAnalyst({ llm: recordedClient(dir, "record", simulatedClaude("good"), "simulated"), data: data(), now: () => NOW }).analyze("tokaido", delayed);
    expect(readdirSync(dir)).toHaveLength(3);
    const rep = await new DisruptionAnalyst({ llm: recordedClient(dir, "replay"), data: data(), now: () => NOW }).analyze("tokaido", delayed);
    expect(rep).toEqual(rec);
    await expect(recordedClient(dir, "replay").create({ model: "x", max_tokens: 1, messages: [] })).rejects.toBeInstanceOf(RecordingMissingError);
  });

  it("status hash ignores digit churn but not kind", () => {
    expect(statusHash({ kind: "delayed", delayMinutes: 21, message: "約21分" })).toBe(statusHash({ kind: "delayed", delayMinutes: 24, message: "約24分" }));
    expect(statusHash({ kind: "delayed", delayMinutes: 21, message: "x" })).not.toBe(statusHash({ kind: "suspended", delayMinutes: 21, message: "x" }));
  });

  it("reads resume times stated by the operator", () => {
    expect(statedResumeTime(["9時30分頃に運転再開の見込みです"])).toEqual({ hour: 9, minute: 30 });
    expect(statedResumeTime(["Service is expected to resume at 10:15."])).toEqual({ hour: 10, minute: 15 });
  });
});
