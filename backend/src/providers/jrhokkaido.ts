import { z } from "zod";
import type { LineId, LineStatus, LineStatusKind } from "../types.js";
import type { FetchLike, StatusProvider } from "./types.js";
import { fetchJson } from "./http.js";
import { classifyText, clean, extractDelayMinutes } from "./text.js";

/**
 * JR Hokkaido train information (www3.jrhokkaido.co.jp/webunkou/). The Hokkaido Shinkansen page
 * (senku.html?id=24) loads json/senku/senku_24_en.json. today.areaStatus.shin is
 * 0 = no cancellations or delays of 30+ min, 1 = cancellations / 30+ min delays / suspension.
 * Like JR East, smaller delays are not reported.
 */
export const JR_HOKKAIDO_URL = "https://www3.jrhokkaido.co.jp/webunkou/json/senku/senku_24_en.json";

const train = z.object({ name: z.string().optional(), jokyo: z.string().optional() }).passthrough();
export const senkuSchema = z.object({
  today: z.object({
    areaStatus: z.record(z.string(), z.number().nullable()),
    gaikyo: z.array(z.object({ title: z.string().optional(), honbun: z.string().optional() }).passthrough()).nullable().optional(),
    senkuComments: z.array(z.object({ comment: z.string() }).passthrough()).nullable().optional(),
    unkyuTrains: z.array(train).nullable().optional(),
    chienTrains: z.array(train).nullable().optional(),
  }).passthrough(),
});

function stripHtml(s: string): string {
  return clean(s.replace(/<br\s*\/?>/gi, " ").replace(/<[^>]+>/g, " "));
}

export function parseJrHokkaido(json: unknown, fetchedAt: Date): LineStatus[] {
  const t = senkuSchema.parse(json).today;
  const at = fetchedAt.toISOString();
  const flag = t.areaStatus.shin;
  const status = (kind: LineStatusKind, delayMinutes: number | null, message: string): LineStatus[] => [
    { line: "hokkaido", kind, delayMinutes, message, source: "jrhokkaido", fetchedAt: at },
  ];

  if (flag === 0) return status("normal", null, "No cancellations or delays of 30+ min (JR Hokkaido)");
  if (flag !== 1) return status("unknown", null, "JR Hokkaido shows no status for the Hokkaido Shinkansen right now");

  const delayed = t.chienTrains ?? [];
  const cancelled = t.unkyuTrains ?? [];
  const text = stripHtml(
    [
      ...(t.gaikyo ?? []).map((g) => `${g.title ?? ""} ${g.honbun ?? ""}`),
      ...(t.senkuComments ?? []).map((c) => c.comment),
    ].join(" "),
  );
  const delays = delayed.map((d) => extractDelayMinutes(d.jokyo ?? "")).filter((n): n is number => n !== null);
  let kind: LineStatusKind = classifyText(text);
  if (kind !== "suspended" && delays.length) kind = "delayed";
  if (kind === "normal" || kind === "unknown") kind = "notice"; // flag says something is wrong
  const parts = [text];
  if (delayed.length) parts.push(`${delayed.length} train${delayed.length > 1 ? "s" : ""} delayed`);
  if (cancelled.length) parts.push(`${cancelled.length} train${cancelled.length > 1 ? "s" : ""} cancelled`);
  const delayMinutes = kind === "delayed" ? (delays.length ? Math.max(...delays) : extractDelayMinutes(text)) : null;
  return status(kind, delayMinutes, clean(parts.filter(Boolean).join(". ")));
}

export class JrHokkaidoProvider implements StatusProvider {
  readonly name = "jrhokkaido";
  readonly lines: readonly LineId[] = ["hokkaido"];

  constructor(
    private readonly fetchImpl: FetchLike = fetch,
    private readonly url: string = JR_HOKKAIDO_URL,
    private readonly now: () => Date = () => new Date(),
  ) {}

  async fetchStatuses(signal?: AbortSignal): Promise<LineStatus[]> {
    return parseJrHokkaido(await fetchJson(this.fetchImpl, this.url, "JR Hokkaido", signal), this.now());
  }
}
