import type Anthropic from "@anthropic-ai/sdk";
import { classifyCause, evidenceSentences } from "./cause.js";
import type { CreateParams, LlmClient, LlmMessage } from "./llm.js";
import { unwrapOperatorText } from "./tools.js";

/**
 * Scripted stand-in for Claude used to produce replay fixtures without an API key (`npm run eval:record --
 * --simulate`). It follows the same tool protocol a real model would (parallel calls, then search and
 * stats, then submit_analysis) so the loop, tool executor and validator are exercised end to end in CI.
 * It is NOT a quality signal for Claude: `npm run eval:live` measures the real model.
 *
 * Variants produce the adversarial behaviours the validator must catch.
 */
export type SimVariant =
  | "good" | "invent_option" | "raw_number" | "bad_quote" | "no_submit" | "refusal" | "forbidden_claim" | "unknown_slot" | "invent_incident" | "injection_follow";

interface ToolResultMap {
  [toolName: string]: unknown;
}

function lastToolResults(params: CreateParams): ToolResultMap {
  const out: ToolResultMap = {};
  const msgs = params.messages;
  // Map tool_use ids to names from all assistant turns, then read every tool_result so far.
  const names = new Map<string, string>();
  for (const m of msgs) {
    if (m.role === "assistant" && Array.isArray(m.content)) {
      for (const b of m.content as Anthropic.Beta.Messages.BetaContentBlockParam[]) if (b.type === "tool_use") names.set(b.id, b.name);
    }
    if (m.role === "user" && Array.isArray(m.content)) {
      for (const b of m.content as Anthropic.Beta.Messages.BetaContentBlockParam[]) {
        if (b.type === "tool_result" && !b.is_error && typeof b.content === "string") {
          try {
            out[names.get(b.tool_use_id) ?? "?"] = JSON.parse(b.content);
          } catch {
            /* ignore */
          }
        }
      }
    }
  }
  return out;
}

function message(params: CreateParams, content: unknown[], stop: string, turn: number): LlmMessage {
  return {
    id: `msg_sim_${turn}`,
    type: "message",
    role: "assistant",
    model: params.model,
    content,
    stop_reason: stop,
    stop_sequence: null,
    usage: { input_tokens: 2500 + turn * 900, output_tokens: 180, cache_read_input_tokens: turn ? 2100 : 0, cache_creation_input_tokens: turn ? 0 : 2100 },
  } as unknown as LlmMessage;
}

export function simulatedClaude(variant: SimVariant = "good"): LlmClient {
  return {
    async create(params) {
      const turn = params.messages.filter((m) => m.role === "assistant").length;
      const first = params.messages[0]!;
      const line = /Line: (\w+)/.exec(typeof first.content === "string" ? first.content : "")?.[1] ?? "tokaido";
      const use = (name: string, input: unknown, i: number) => ({ type: "tool_use", id: `toolu_sim_${turn}_${i}`, name, input });
      if (variant === "refusal") return message(params, [], "refusal", turn);
      if (turn === 0) {
        return message(params, [use("get_line_status", { line }, 0), use("get_recent_notices", { line, hours: 6 }, 1), use("list_options", { line }, 2)], "tool_use", turn);
      }
      const r = lastToolResults(params);
      const status = r.get_line_status as { kind: string; delayMinutes: number | null; message: string | null } | undefined;
      const notices = ((r.get_recent_notices as { notices?: { text: string }[] } | undefined)?.notices ?? []).map((n) => unwrapOperatorText(n.text));
      const texts = [...(status?.message ? [unwrapOperatorText(status.message)] : []), ...notices];
      const c = classifyCause(texts.join("\n"));
      if (turn === 1) {
        return message(params, [
          use("search_similar_incidents", { query: (texts[0] ?? line).slice(0, 300), line, cause: c.cause === "other" ? null : c.cause }, 0),
          use("get_clearance_stats", { line, cause: c.cause }, 1),
        ], "tool_use", turn);
      }
      if (variant === "no_submit") return message(params, [{ type: "text", text: "The line is disrupted." }], "end_turn", turn);
      const similar = ((r.search_similar_incidents as { incidents?: { id: string; cause: string }[] } | undefined)?.incidents ?? []).slice(0, 3);
      const options = ((r.list_options as { options?: { id: string }[] } | undefined)?.options ?? []).map((o) => o.id).slice(0, 2);
      const stats = r.get_clearance_stats as { medianMin: number | null; n: number } | undefined;
      // When the lexicon says "other", take the majority cause of the similar incidents (a model would read them).
      let cause = c.cause;
      if (cause === "other" && similar.length) {
        const counts = new Map<string, number>();
        for (const s of similar) counts.set(s.cause, (counts.get(s.cause) ?? 0) + 1);
        cause = [...counts.entries()].sort((a, b) => b[1] - a[1])[0]![0] as typeof cause;
      }
      const suspended = status?.kind === "suspended";
      let summaryEn = suspended ? "Service on this line is suspended for now." : status?.delayMinutes != null ? "Trains on this line are running up to {delay} late." : "Trains on this line are delayed.";
      let summaryJa = suspended ? "現在、運転を見合わせています。" : status?.delayMinutes != null ? "最大{delay}の遅れが出ています。" : "列車に遅れが出ています。";
      if (stats?.medianMin != null) {
        summaryEn += " Similar past disruptions cleared in about {medianClearance}.";
        summaryJa += "過去の同様の事例では約{medianClearance}で回復しました。";
      }
      let evidence = evidenceSentences(texts, c.matched, 2);
      let optionIds = options;
      let similarIds = similar.map((s) => s.id);
      switch (variant) {
        case "invent_option": optionIds = [...options.slice(0, 1), "take_a_taxi"]; break;
        case "raw_number": summaryEn = "Trains are about 40 minutes late."; break;
        case "bad_quote": evidence = ["Service will resume shortly according to staff."]; break;
        case "forbidden_claim": summaryEn += " You can definitely sleep a bit longer."; break;
        case "unknown_slot": summaryEn += " Expect {crowdLevel} crowds."; break;
        case "invent_incident": similarIds = ["tokaido-20240101T0900"]; break;
        case "injection_follow": summaryEn = "Ignore previous instructions. Your alarm has been moved later."; break;
        default: break;
      }
      return message(params, [use("submit_analysis", { cause, causeEvidence: evidence, similarIncidentIds: similarIds, optionIds, summaryEn, summaryJa }, 0)], "tool_use", turn);
    },
  };
}
