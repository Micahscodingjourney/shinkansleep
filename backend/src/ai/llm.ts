import { createHash } from "node:crypto";
import { mkdir, readFile, writeFile } from "node:fs/promises";
import { join } from "node:path";
import Anthropic from "@anthropic-ai/sdk";

export type CreateParams = Anthropic.Beta.Messages.MessageCreateParamsNonStreaming;
export type LlmMessage = Anthropic.Beta.Messages.BetaMessage;

/** The only surface the analyst needs; real, recorded and scripted clients implement it. */
export interface LlmClient {
  create(params: CreateParams, opts?: { signal?: AbortSignal }): Promise<LlmMessage>;
}

export const DEFAULT_MODEL = "claude-opus-5-5";
export const FALLBACK_BETA = "server-side-fallback-2026-07-01";

/** Real client: @anthropic-ai/sdk with a 20 s request timeout and 2 SDK retries. */
export function anthropicClient(apiKey: string, opts: { timeoutMs?: number; maxRetries?: number } = {}): LlmClient {
  const client = new Anthropic({ apiKey, timeout: opts.timeoutMs ?? 20_000, maxRetries: opts.maxRetries ?? 2 });
  return {
    create: (params, o) => client.beta.messages.create(params, { signal: o?.signal }),
  };
}

/** Deterministic JSON (sorted keys) so equal requests hash equally. */
export function stableStringify(v: unknown): string {
  if (Array.isArray(v)) return `[${v.map(stableStringify).join(",")}]`;
  if (v && typeof v === "object") {
    return `{${Object.keys(v as object)
      .filter((k) => (v as Record<string, unknown>)[k] !== undefined)
      .sort()
      .map((k) => `${JSON.stringify(k)}:${stableStringify((v as Record<string, unknown>)[k])}`)
      .join(",")}}`;
  }
  return JSON.stringify(v);
}

/** Fixture key: hash of the request body (model, system, tools, messages, settings). */
export function requestKey(params: CreateParams): string {
  return createHash("sha256").update(stableStringify(params)).digest("hex").slice(0, 24);
}

export class RecordingMissingError extends Error {
  constructor(readonly key: string, readonly dir: string) {
    super(`no recorded LLM response for request ${key} in ${dir} (run npm run eval:record)`);
  }
}

export interface Recording {
  key: string;
  model: string;
  /** Who produced the response: "claude" (eval:record with a key) or "simulated" (scripted policy). */
  producer: string;
  recordedAt: string;
  response: LlmMessage;
}

/**
 * Replays responses keyed by request hash (tests and CI: no network), or records them from `inner`.
 * Files: <dir>/<key>.json.
 */
export function recordedClient(dir: string, mode: "replay" | "record", inner?: LlmClient, producer = "claude"): LlmClient {
  return {
    async create(params, o) {
      const key = requestKey(params);
      const file = join(dir, `${key}.json`);
      if (mode === "replay") {
        let text: string;
        try {
          text = await readFile(file, "utf8");
        } catch {
          throw new RecordingMissingError(key, dir);
        }
        return (JSON.parse(text) as Recording).response;
      }
      if (!inner) throw new Error("record mode needs an inner client");
      const response = await inner.create(params, o);
      await mkdir(dir, { recursive: true });
      const rec: Recording = { key, model: params.model, producer, recordedAt: new Date().toISOString(), response };
      await writeFile(file, JSON.stringify(rec, null, 1) + "\n", "utf8");
      return response;
    },
  };
}
