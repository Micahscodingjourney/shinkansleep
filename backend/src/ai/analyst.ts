import { createHash } from "node:crypto";
import type Anthropic from "@anthropic-ai/sdk";
import type { LineId, LineStatus, LineStatusKind } from "../types.js";
import { type CauseCategory, classifyCause, evidenceSentences } from "./cause.js";
import { checkGrounding, type Fact, rawNumbers } from "./grounding.js";
import { incidentDurationMin } from "./incidents.js";
import { DEFAULT_MODEL, FALLBACK_BETA, type CreateParams, type LlmClient, type LlmMessage } from "./llm.js";
import { OPTIONS } from "./options.js";
import { PROMPT_VERSION, REMINDER, SYSTEM_PROMPT, userPrompt } from "./prompts.js";
import { DisruptionAnalysisDraft, SLOTS, type Slot } from "./schema.js";
import type { ClearanceInterval } from "./survival.js";
import { type AnalystData, toolDefinitions, ToolSession, unwrapOperatorText } from "./tools.js";

/** Interval fields merged into `clearance` (the interval's own sample size is `intervalN`; `n` stays the KM pool size). */
export type ClearanceIntervalFields = Omit<ClearanceInterval, "n"> & { intervalN: number };

export interface DisruptionAnalysis {
  line: LineId;
  statusKind: LineStatusKind;
  statusHash: string;
  generatedAt: string;
  cause: CauseCategory;
  causeEvidence: string[];
  /**
   * Kaplan-Meier quantiles of past durations (medianMin, p25Min, p75Min over `n` incidents, `basis` pool; the
   * numbers the summary's slots use) plus, when history allows, the clearance interval with 90% coverage
   * (ai/survival.ts clearanceInterval): lowAt/highAt, lowMin/highMin (from now), method, `intervalN`, `cell`.
   */
  clearance: { medianMin: number | null; p25Min: number | null; p75Min: number | null; n: number; basis: string } & Partial<ClearanceIntervalFields>;
  similar: { id: string; date: string; durationMin: number | null; place: string | null }[];
  options: { id: string; kind: string; textEn: string; textJa: string }[];
  summaryEn: string;
  summaryJa: string;
  source: "claude" | "rules";
  model: string | null;
  promptVersion: string;
}

export interface AnalystTrace {
  source: "claude" | "rules";
  /** Why the Claude path was not used (null when it was). */
  failure: string | null;
  turns: number;
  toolCalls: { name: string; isError: boolean }[];
  usage: { inputTokens: number; outputTokens: number; cacheReadTokens: number; cacheCreationTokens: number };
  latencyMs: number;
  stopReasons: string[];
}

/** Hash of the status that triggers a new analysis: kind, delay bucket, message with digits collapsed. */
export function statusHash(s: Pick<LineStatus, "kind" | "delayMinutes" | "message">): string {
  const bucket = s.delayMinutes === null ? "na" : String(Math.floor(s.delayMinutes / 10) * 10);
  return createHash("sha256").update(`${s.kind}|${bucket}|${(s.message ?? "").replace(/\d+/g, "#")}`).digest("hex").slice(0, 16);
}

const fmtDuration = (min: number, lang: "en" | "ja") => {
  const h = Math.floor(min / 60);
  const m = min % 60;
  if (lang === "ja") return h ? `${h}時間${m ? `${m}分` : ""}` : `${m}分`;
  return h ? `${h} h${m ? ` ${m} min` : ""}` : `${m} min`;
};

/** A resumption time stated in an operator text ("10:30頃に運転再開", "resume at around 10:30"). */
export function statedResumeTime(texts: readonly string[]): { hour: number; minute: number } | null {
  for (const raw of texts) {
    const t = raw.normalize("NFKC");
    const m =
      /(\d{1,2})(?::|時)(\d{2})?分?頃?(?:に|を目途に|めどに)?[^。]{0,12}(?:再開|運転を再開)/.exec(t) ??
      /resum\w*[^.]{0,20}?(?:at|around|by)\s*(?:about\s*)?(\d{1,2}):(\d{2})/i.exec(t);
    if (m) {
      const hour = Number(m[1]);
      const minute = Number(m[2] ?? 0);
      if (hour < 24 && minute < 60) return { hour, minute };
    }
  }
  return null;
}

export interface ValidationContext {
  line: LineId;
  status: LineStatus;
  session: ToolSession;
}

export type DraftValidation = { ok: true; analysis: Omit<DisruptionAnalysis, "source" | "model" | "generatedAt"> } | { ok: false; reason: string };

/**
 * Deterministic disposer for a draft (Claude's or the rules'): schema, evidence and id grounding, slots,
 * raw-number ban, then number/entity/claim checks on the filled text.
 */
export function validateDraft(input: unknown, ctx: ValidationContext): DraftValidation {
  const parsed = DisruptionAnalysisDraft.safeParse(input);
  if (!parsed.success) return { ok: false, reason: `schema: ${parsed.error.issues.map((i) => `${i.path.join(".")} ${i.message}`).join("; ")}` };
  const d = parsed.data;
  const { session, status, line } = ctx;
  const texts = session.texts.map((t) => t.normalize("NFKC"));
  for (const e of d.causeEvidence) {
    const q = unwrapOperatorText(e).normalize("NFKC");
    if (q.length < 2 || !texts.some((t) => t.includes(q))) return { ok: false, reason: `evidence not in operator texts: ${e.slice(0, 60)}` };
  }
  for (const id of d.similarIncidentIds) if (!session.incidentIds.has(id)) return { ok: false, reason: `incident id not returned by a tool: ${id}` };
  for (const id of d.optionIds) if (!session.optionIds.has(id)) return { ok: false, reason: `option id not returned by list_options: ${id}` };

  const resume = statedResumeTime(session.texts);
  const cl = session.clearance;
  const values: Partial<Record<Slot, { en: string; ja: string; fact: Fact }>> = {};
  if (status.delayMinutes !== null) values.delay = { en: `${status.delayMinutes} min`, ja: `${status.delayMinutes}分`, fact: { id: "delay", type: "minutes", value: status.delayMinutes } };
  if (cl?.medianMin != null) values.medianClearance = { en: fmtDuration(cl.medianMin, "en"), ja: fmtDuration(cl.medianMin, "ja"), fact: { id: "medianClearance", type: "minutes", value: cl.medianMin } };
  if (cl?.p75Min != null) values.p75Clearance = { en: fmtDuration(cl.p75Min, "en"), ja: fmtDuration(cl.p75Min, "ja"), fact: { id: "p75Clearance", type: "minutes", value: cl.p75Min } };
  if (resume) {
    const hh = `${resume.hour}:${String(resume.minute).padStart(2, "0")}`;
    values.resumeTime = { en: hh, ja: `${resume.hour}時${resume.minute ? `${resume.minute}分` : ""}`, fact: { id: "resumeTime", type: "clock", hour: resume.hour, minute: resume.minute } };
  }
  if (d.similarIncidentIds.length) values.similarCount = { en: String(d.similarIncidentIds.length), ja: `${d.similarIncidentIds.length}件`, fact: { id: "similarCount", type: "int", value: d.similarIncidentIds.length } };

  const fill = (text: string, lang: "en" | "ja"): { text: string } | { error: string } => {
    const raw = rawNumbers(text);
    if (raw.length) return { error: `raw number in model text: ${raw.join(", ")}` };
    let missing: string | null = null;
    const out = text.replace(/\{([a-zA-Z]+)\}/g, (_, name: string) => {
      if (!(SLOTS as readonly string[]).includes(name)) {
        missing ??= `unknown slot {${name}}`;
        return "";
      }
      const v = values[name as Slot];
      if (!v) {
        missing ??= `slot {${name}} has no value`;
        return "";
      }
      return v[lang];
    });
    return missing ? { error: missing } : { text: out };
  };
  const en = fill(d.summaryEn, "en");
  if ("error" in en) return { ok: false, reason: `summaryEn: ${en.error}` };
  const ja = fill(d.summaryJa, "ja");
  if ("error" in ja) return { ok: false, reason: `summaryJa: ${ja.error}` };
  const chosen = OPTIONS.filter((o) => d.optionIds.includes(o.id));
  const facts: Fact[] = [...Object.values(values).map((v) => v.fact), { id: "line", type: "line", value: line }, { id: "statusKind", type: "text", value: status.kind }];
  for (const [lang, text] of [["en", en.text], ["ja", ja.text]] as const) {
    const rep = checkGrounding(text, facts, { statusKind: status.kind, line, forbidAlarmTalk: true, allowedEntityText: chosen.map((o) => `${o.textEn} ${o.textJa}`).join(" ") });
    if (!rep.ok) return { ok: false, reason: `grounding (${lang}): ${[...rep.unsupportedNumbers, ...rep.unsupportedEntities, ...rep.forbiddenClaims].join(", ")}` };
  }
  const incidents = new Map(session.incidentList.map((i) => [i.id, i]));
  return {
    ok: true,
    analysis: {
      line,
      statusKind: status.kind,
      statusHash: statusHash(status),
      cause: d.cause,
      causeEvidence: d.causeEvidence.map(unwrapOperatorText),
      clearance: { medianMin: cl?.medianMin ?? null, p25Min: cl?.p25Min ?? null, p75Min: cl?.p75Min ?? null, n: cl?.n ?? 0, basis: cl?.source ?? "none" },
      similar: d.similarIncidentIds.map((id) => {
        const inc = incidents.get(id)!;
        return { id, date: inc.start.slice(0, 10), durationMin: inc.censored ? null : Math.round(incidentDurationMin(inc)), place: inc.place };
      }),
      options: chosen.map((o) => ({ id: o.id, kind: o.kind, textEn: o.textEn, textJa: o.textJa })),
      summaryEn: en.text,
      summaryJa: ja.text,
      promptVersion: PROMPT_VERSION,
    },
  };
}

const CAUSE_EN: Record<CauseCategory, string> = {
  signal: "a signal problem", power: "a power problem", rolling_stock: "a train malfunction", track: "a track problem", snow: "snow", wind: "strong wind",
  rain: "heavy rain", earthquake: "an earthquake", person_injury: "an accident involving a person", animal: "a collision with an animal",
  obstacle: "an obstacle on the line", inspection: "a track inspection", congestion: "congestion", other: "",
};
const CAUSE_JA: Record<CauseCategory, string> = {
  signal: "信号トラブル", power: "電力設備のトラブル", rolling_stock: "車両の不具合", track: "線路の不具合", snow: "雪", wind: "強風", rain: "大雨",
  earthquake: "地震", person_injury: "人身事故", animal: "動物との衝突", obstacle: "線路上の支障物", inspection: "線路の点検", congestion: "混雑", other: "",
};

/** Deterministic analyst: lexicon cause, top retrieval hits, Kaplan-Meier clearance, templated summaries. */
export async function ruleBasedDraft(line: LineId, status: LineStatus, session: ToolSession): Promise<DisruptionAnalysisDraft> {
  await session.run("get_line_status", { line });
  await session.run("get_recent_notices", { line, hours: 6 });
  await session.run("list_options", { line });
  const texts = [...new Set(session.texts)];
  const c = classifyCause(texts.join("\n"));
  await session.run("search_similar_incidents", { query: texts.join("\n").slice(0, 500) || line, line, cause: c.cause === "other" ? null : c.cause });
  await session.run("get_clearance_stats", { line, cause: c.cause });
  const st = session.status ?? status;
  const cl = session.clearance;
  const similar = [...session.incidentIds].slice(0, 3);
  const en: string[] = [];
  const ja: string[] = [];
  const causeEn = CAUSE_EN[c.cause];
  const causeJa = CAUSE_JA[c.cause];
  if (st.kind === "suspended") {
    en.push(causeEn ? `Service is suspended because of ${causeEn}.` : "Service is suspended.");
    ja.push(causeJa ? `${causeJa}の影響で運転を見合わせています。` : "運転を見合わせています。");
  } else {
    en.push(st.delayMinutes !== null ? `Trains are running up to {delay} late${causeEn ? ` because of ${causeEn}` : ""}.` : `Trains are delayed${causeEn ? ` because of ${causeEn}` : ""}.`);
    ja.push(st.delayMinutes !== null ? `${causeJa ? `${causeJa}の影響で、` : ""}最大{delay}の遅れが出ています。` : `${causeJa ? `${causeJa}の影響で、` : ""}列車に遅れが出ています。`);
  }
  if (statedResumeTime(session.texts)) {
    en.push("The operator expects to resume around {resumeTime}.");
    ja.push("{resumeTime}頃の再開見込みです。");
  } else if (cl?.medianMin != null && cl.n >= 3) {
    en.push("Similar disruptions usually cleared in about {medianClearance}.");
    ja.push("過去の同様の事例では約{medianClearance}で平常に戻りました。");
  }
  const optionIds = listedOptionIds(session).slice(0, 3);
  return {
    cause: c.cause,
    causeEvidence: evidenceSentences(texts, c.matched, 2),
    similarIncidentIds: similar,
    optionIds,
    summaryEn: en.join(" "),
    summaryJa: ja.join(""),
  };
}

function listedOptionIds(session: ToolSession): string[] {
  return OPTIONS.map((o) => o.id).filter((id) => session.optionIds.has(id));
}

export interface AnalystDeps {
  llm: LlmClient | null;
  data: AnalystData;
  now: () => Date;
  model?: string;
  effort?: "low" | "medium" | "high";
  /** Whole-analysis budget (default 30 s). */
  budgetMs?: number;
  maxTurns?: number;
  logger?: Pick<Console, "warn" | "log">;
}

/** Server-side refusal fallback is available on the Opus/Sonnet/Fable/Mythos lines, not on Haiku. */
export function supportsServerFallback(model: string): boolean {
  return /opus|sonnet|fable|mythos/.test(model);
}

/**
 * Claude agent loop over our own data (manual loop, strict tools, terminal submit_analysis tool, prompt
 * caching), with a deterministic validator. Without an LLM, or on any failure, the rule-based analyst.
 */
export class DisruptionAnalyst {
  readonly model: string;
  constructor(private readonly deps: AnalystDeps) {
    this.model = deps.model ?? DEFAULT_MODEL;
  }

  async analyze(line: LineId, status: LineStatus): Promise<DisruptionAnalysis> {
    return (await this.analyzeDetailed(line, status)).analysis;
  }

  /** Rule-based analysis (fast path; also the fallback). */
  async rules(line: LineId, status: LineStatus, failure: string | null = null, started = Date.now()): Promise<{ analysis: DisruptionAnalysis; trace: AnalystTrace }> {
    const session = new ToolSession(this.deps.data, this.deps.now);
    const draft = await ruleBasedDraft(line, status, session);
    let v = validateDraft(draft, { line, status: session.status ?? status, session });
    if (!v.ok) {
      // Should not happen (rules are grounded by construction); degrade to slot-free text.
      this.deps.logger?.warn(`[ai] rules draft failed validation: ${v.reason}`);
      v = validateDraft({ ...draft, causeEvidence: [], summaryEn: "Trains on this line are disrupted. Check the operator's updates.", summaryJa: "運行に乱れが出ています。運行会社の最新情報をご確認ください。" }, { line, status: session.status ?? status, session });
    }
    if (!v.ok) throw new Error(`rules analyst invalid: ${v.reason}`);
    return {
      analysis: { ...v.analysis, generatedAt: this.deps.now().toISOString(), source: "rules", model: null },
      trace: { source: "rules", failure, turns: 0, toolCalls: session.calls.map((c) => ({ name: c.name, isError: c.isError })), usage: zeroUsage(), latencyMs: Date.now() - started, stopReasons: [] },
    };
  }

  buildParams(messages: Anthropic.Beta.Messages.BetaMessageParam[]): CreateParams {
    return {
      model: this.model,
      max_tokens: 4000,
      system: [{ type: "text", text: SYSTEM_PROMPT }],
      tools: toolDefinitions(),
      tool_choice: { type: "auto" },
      messages,
      cache_control: { type: "ephemeral" },
      output_config: { effort: this.deps.effort ?? "low" },
      ...(supportsServerFallback(this.model) ? { betas: [FALLBACK_BETA], fallbacks: "default" as const } : {}),
    };
  }

  async analyzeDetailed(line: LineId, status: LineStatus): Promise<{ analysis: DisruptionAnalysis; trace: AnalystTrace }> {
    const started = Date.now();
    if (!this.deps.llm) return this.rules(line, status, "no_api_key", started);
    const llm = this.deps.llm;
    const session = new ToolSession(this.deps.data, this.deps.now);
    const usage = zeroUsage();
    const stopReasons: string[] = [];
    const messages: Anthropic.Beta.Messages.BetaMessageParam[] = [{ role: "user", content: userPrompt(line, status.kind, this.deps.now()) }];
    const ctrl = new AbortController();
    const timer = setTimeout(() => ctrl.abort(), this.deps.budgetMs ?? 30_000);
    let turns = 0;
    let reminded = false;
    const fail = async (reason: string) => {
      this.deps.logger?.warn(`[ai] analyst fallback to rules for ${line}: ${reason}`);
      const r = await this.rules(line, status, reason, started);
      return { analysis: r.analysis, trace: { ...r.trace, turns, usage, stopReasons, toolCalls: [...session.calls.map((c) => ({ name: c.name, isError: c.isError })), ...r.trace.toolCalls] } };
    };
    try {
      for (; turns < (this.deps.maxTurns ?? 6); ) {
        let resp: LlmMessage;
        try {
          resp = await llm.create(this.buildParams(messages), { signal: ctrl.signal });
        } catch (err) {
          return await fail(`llm_error: ${(err as Error)?.message ?? err}`);
        }
        turns++;
        addUsage(usage, resp);
        stopReasons.push(String(resp.stop_reason));
        if (resp.stop_reason === "refusal") return await fail("refusal");
        if (resp.stop_reason === "max_tokens") return await fail("max_tokens");
        messages.push({ role: "assistant", content: resp.content as Anthropic.Beta.Messages.BetaContentBlockParam[] });
        const uses = resp.content.filter((b): b is Anthropic.Beta.Messages.BetaToolUseBlock => b.type === "tool_use");
        const submit = uses.find((u) => u.name === "submit_analysis");
        if (submit) {
          session.calls.push({ name: "submit_analysis", input: submit.input, isError: false, ms: 0 });
          const v = validateDraft(submit.input, { line, status: session.status ?? status, session });
          if (!v.ok) return await fail(`validation: ${v.reason}`);
          clearTimeout(timer);
          return {
            analysis: { ...v.analysis, generatedAt: this.deps.now().toISOString(), source: "claude", model: resp.model ?? this.model },
            trace: { source: "claude", failure: null, turns, toolCalls: session.calls.map((c) => ({ name: c.name, isError: c.isError })), usage, latencyMs: Date.now() - started, stopReasons },
          };
        }
        if (resp.stop_reason === "pause_turn") continue;
        if (!uses.length) {
          if (reminded) return await fail("no_submit");
          reminded = true;
          messages.push({ role: "user", content: REMINDER });
          continue;
        }
        // Run all tool calls of this turn in parallel; return every result in one user message.
        const results = await Promise.all(uses.map((u) => session.run(u.name, u.input)));
        messages.push({
          role: "user",
          content: uses.map((u, i) => ({ type: "tool_result" as const, tool_use_id: u.id, content: results[i]!.content, ...(results[i]!.isError ? { is_error: true } : {}) })),
        });
      }
      return await fail("max_turns");
    } finally {
      clearTimeout(timer);
    }
  }
}

function zeroUsage(): AnalystTrace["usage"] {
  return { inputTokens: 0, outputTokens: 0, cacheReadTokens: 0, cacheCreationTokens: 0 };
}

function addUsage(u: AnalystTrace["usage"], m: LlmMessage) {
  u.inputTokens += m.usage?.input_tokens ?? 0;
  u.outputTokens += m.usage?.output_tokens ?? 0;
  u.cacheReadTokens += m.usage?.cache_read_input_tokens ?? 0;
  u.cacheCreationTokens += m.usage?.cache_creation_input_tokens ?? 0;
}
