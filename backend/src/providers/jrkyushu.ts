import { load } from "cheerio";
import type { LineId, LineStatus, LineStatusKind } from "../types.js";
import { type FetchLike, type StatusProvider, USER_AGENT } from "./types.js";
import { classifyText, clean, extractDelayMinutes } from "./text.js";

/**
 * JR Kyushu train information (www.jrkyushu.co.jp/trains/info/). The official page loads
 * data/IDS2Web.xml: one <aif> per area with <nm> (area key), <sts> (1 = delays etc.) and, when
 * sts is 1, <eif><time/><txt/></eif> notices. data/shin.txt / data/nishi.txt hold a one-character
 * flag, "1" = long-term suspension of part of the line.
 */
export const JR_KYUSHU_BASE = "https://www.jrkyushu.co.jp/trains/info/data/";

const AREAS: Record<string, { line: "kyushu" | "nishiKyushu"; flagFile: string }> = {
  "Kyushu-Shinkansen": { line: "kyushu", flagFile: "shin.txt" },
  "Nishi-Kyushu-Shinkansen": { line: "nishiKyushu", flagFile: "nishi.txt" },
};

export interface JrKyushuData {
  xml: string;
  /** Long-term suspension flags by line; missing = "0" (as on the official page). */
  longTerm?: Partial<Record<"kyushu" | "nishiKyushu", string>>;
}

export function parseJrKyushu(data: JrKyushuData, fetchedAt: Date): LineStatus[] {
  const $ = load(data.xml, { xml: true });
  const at = fetchedAt.toISOString();
  const out: LineStatus[] = [];
  $("aif").each((_, el) => {
    const area = AREAS[clean($(el).children("nm").first().text())];
    if (!area) return;
    const sts = clean($(el).children("sts").first().text());
    const longTerm = (data.longTerm?.[area.line] ?? "0").trim().charAt(0) === "1";
    const notices = $(el)
      .find("eif txt")
      .map((__, t) => clean($(t).text()))
      .get()
      .filter(Boolean);
    let kind: LineStatusKind;
    let message: string;
    let delayMinutes: number | null = null;
    if (sts === "1") {
      message = notices.join(" / ") || "遅れ等が発生しています。";
      kind = classifyText(message);
      if (kind === "normal" || kind === "unknown") kind = "notice"; // the flag says something is wrong
      if (kind === "delayed") delayMinutes = extractDelayMinutes(message);
    } else if (longTerm) {
      kind = "suspended";
      message = "長期の運転見合わせ区間があります。(Part of the line is suspended long-term.)";
    } else if (sts === "0") {
      kind = "normal";
      message = "No delay information (JR Kyushu)";
    } else {
      kind = "unknown";
      message = "JR Kyushu status not recognized";
    }
    if (message.length > 280) message = message.slice(0, 277) + "…";
    out.push({ line: area.line, kind, delayMinutes, message, source: "jrkyushu", fetchedAt: at });
  });
  if (!out.length) throw new Error("JR Kyushu XML: no Shinkansen areas found (format changed?)");
  return out;
}

export class JrKyushuProvider implements StatusProvider {
  readonly name = "jrkyushu";
  readonly lines: readonly LineId[] = ["kyushu", "nishiKyushu"];

  constructor(
    private readonly fetchImpl: FetchLike = fetch,
    private readonly base: string = JR_KYUSHU_BASE,
    private readonly now: () => Date = () => new Date(),
  ) {}

  private async get(file: string, signal?: AbortSignal): Promise<string> {
    const res = await this.fetchImpl(`${this.base}${file}`, { headers: { "User-Agent": USER_AGENT }, signal });
    if (!res.ok) throw new Error(`JR Kyushu HTTP ${res.status} for ${file}`);
    return (await res.text()).replace(/^﻿/, "");
  }

  async fetchStatuses(signal?: AbortSignal): Promise<LineStatus[]> {
    const [xml, shin, nishi] = await Promise.all([
      this.get("IDS2Web.xml", signal),
      this.get("shin.txt", signal).catch(() => "0"),
      this.get("nishi.txt", signal).catch(() => "0"),
    ]);
    return parseJrKyushu({ xml, longTerm: { kyushu: shin, nishiKyushu: nishi } }, this.now());
  }
}
