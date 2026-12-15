import { load, type CheerioAPI } from "cheerio";
import type { LineId, LineStatus } from "../types.js";
import { unknownStatus } from "../types.js";
import { type FetchLike, type StatusProvider, USER_AGENT } from "./types.js";
import { classifyText, clean, extractDelayMinutes } from "./text.js";

export const JR_EAST_URL = "https://traininfo.jreast.co.jp/train_info/e/shinkansen.aspx";

type JrEastLine = "tohoku" | "yamagata" | "akita" | "joetsu" | "hokuriku" | "hokkaido";
export const JR_EAST_LINES: readonly JrEastLine[] = ["tohoku", "yamagata", "akita", "joetsu", "hokuriku", "hokkaido"];

/** Line name patterns (EN with/without macrons, plus JA). Requiring "Shinkansen" avoids matching station names. */
const LINE_PATTERNS: Record<JrEastLine, RegExp> = {
  tohoku: /T[oōôŌ]h?oku\s*Shinkansen|東北新幹線/i,
  yamagata: /Yamagata\s*Shinkansen|山形新幹線/i,
  akita: /Akita\s*Shinkansen|秋田新幹線/i,
  joetsu: /J[oōô]h?etsu\s*Shinkansen|上越新幹線/i,
  hokuriku: /Hokuriku\s*Shinkansen|北陸新幹線/i,
  hokkaido: /Hokkaid[oōô]u?\s*Shinkansen|北海道新幹線/i,
};

const STATUS_WORDS = /normal|delay|suspend|operat|running|resum|cancel|schedule|運転|遅れ|見合わせ/gi;
const WHOLE_PAGE_NORMAL = /all\s+(?:shinkansen\s+)?(?:lines|trains)\s+are\s+(?:running|operating)\s+normally|平常通り運転/i;

function linesIn(text: string): JrEastLine[] {
  return JR_EAST_LINES.filter((l) => LINE_PATTERNS[l].test(text));
}

/** Text of an element including <img alt> / title attributes (status icons are often images). */
function richText($: CheerioAPI, el: Parameters<CheerioAPI>[0]): string {
  const node = $(el);
  const alts = node
    .find("img[alt], [title], [aria-label]")
    .map((_, e) => $(e).attr("alt") ?? $(e).attr("title") ?? $(e).attr("aria-label") ?? "")
    .get()
    .filter(Boolean);
  return clean([...alts, node.text()].join(" "));
}

function summarize(blockText: string, line: JrEastLine): string {
  let msg = clean(blockText.replace(LINE_PATTERNS[line], " "));
  // de-duplicate repeated phrases (icon alt + visible label often repeat the same words)
  const parts = msg.split(/(?<=[.。])\s+/).map((p) => p.trim()).filter(Boolean);
  msg = [...new Set(parts)].join(" ");
  // icon alt text + visible label often say the same thing ("Normal operation Normal operation")
  msg = msg.replace(/^(.+?)(?:\s+\1)+$/, "$1");
  if (msg.length > 280) msg = msg.slice(0, 277).trimEnd() + "…";
  return msg;
}

/**
 * Parse the JR East English Shinkansen status page.
 *
 * Deliberately structure-agnostic: for every line we locate the deepest element whose text
 * names that line, then climb to the largest ancestor that names no *other* line. That
 * ancestor's text (incl. icon alt text) is the line's status block. This survives most
 * markup reshuffles (table ↔ list ↔ divs). Throws if nothing recognizable is found so the
 * aggregator can fail safe to "unknown".
 */
export function parseJrEastHtml(html: string, fetchedAt: Date): LineStatus[] {
  const $ = load(html);
  $("script, style, noscript, head, nav, footer, header").remove();
  const at = fetchedAt.toISOString();
  const blocks = new Map<JrEastLine, string>();

  // Current layout (checked against the live page, Dec 2026): one `.rosenBox` per line, with the
  // name in `.rosen_name` and the status in `.rosen_infoBox`. Reading it directly avoids the intro
  // paragraph ("...Yamagata and Akita Shinkansen") being mistaken for the Akita row.
  $(".rosenBox").each((_, box) => {
    const nameText = clean($(box).find(".rosen_name, .name").first().text());
    const line = JR_EAST_LINES.find((l) => LINE_PATTERNS[l].test(nameText));
    const info = $(box).find(".rosen_infoBox").first();
    if (line && info.length && !blocks.has(line)) blocks.set(line, richText($, info.get(0)!));
  });

  const structured = blocks.size > 0;
  for (const line of structured ? [] : JR_EAST_LINES) {
    const pattern = LINE_PATTERNS[line];
    // deepest elements whose text mentions this line
    const candidates = $("body *")
      .filter((_, el) => pattern.test($(el).text()))
      .filter((_, el) => $(el).children().filter((__, c) => pattern.test($(c).text())).length === 0);
    if (!candidates.length) continue;

    // Climb each candidate to the largest ancestor naming no other line, then keep the one that
    // looks most like a status block (menus/link lists mention line names too).
    let best: { text: string; score: number } | null = null;
    candidates.each((_, el) => {
      let container = $(el);
      for (;;) {
        const parent = container.parent();
        if (!parent.length || parent.is("body, html")) break;
        if (linesIn(parent.text()).some((l) => l !== line)) break;
        container = parent;
      }
      const text = richText($, container.get(0)!);
      const score = (text.match(STATUS_WORDS) ?? []).length;
      if (!best || score > best.score) best = { text, score };
    });
    if (best) blocks.set(line, (best as { text: string }).text);
  }

  if (blocks.size === 0) {
    const bodyText = clean($("body").text());
    if (WHOLE_PAGE_NORMAL.test(bodyText)) {
      return JR_EAST_LINES.map((line) => ({
        line, kind: "normal", delayMinutes: null, message: "Normal operation", source: "jreast", fetchedAt: at,
      }));
    }
    throw new Error("JR East page: no Shinkansen lines recognized (markup changed?)");
  }

  const out: LineStatus[] = [];
  for (const line of JR_EAST_LINES) {
    const block = blocks.get(line);
    if (block === undefined) {
      if (line === "hokkaido") continue; // filled from tohoku below
      out.push(unknownStatus(line, "jreast", "Not listed on the JR East status page", fetchedAt));
      continue;
    }
    const message = summarize(block, line);
    // A line listed with no status text at all is ambiguous -> unknown (fail safe).
    const kind = message.length ? classifyText(message) : "unknown";
    const delayMinutes = kind === "delayed" || kind === "notice" ? extractDelayMinutes(message) : null;
    out.push({
      line,
      kind,
      delayMinutes,
      message: message.length ? message : "No status text on JR East page",
      source: "jreast",
      fetchedAt: at,
    });
  }

  // Hokkaido Shinkansen through-runs with Tōhoku (Hayabusa); share its status unless listed separately.
  if (!out.some((s) => s.line === "hokkaido")) {
    const tohoku = out.find((s) => s.line === "tohoku")!;
    out.push({
      ...tohoku,
      line: "hokkaido",
      message: `Shares Tōhoku Shinkansen status (through-running): ${tohoku.message ?? ""}`.trim(),
    });
  }
  return out;
}

export class JrEastProvider implements StatusProvider {
  readonly name = "jreast";
  readonly lines: readonly LineId[] = JR_EAST_LINES;

  constructor(
    private readonly fetchImpl: FetchLike = fetch,
    private readonly url: string = JR_EAST_URL,
    private readonly now: () => Date = () => new Date(),
  ) {}

  async fetchStatuses(signal?: AbortSignal): Promise<LineStatus[]> {
    const res = await this.fetchImpl(this.url, {
      headers: { "User-Agent": USER_AGENT, Accept: "text/html", "Accept-Language": "en" },
      signal,
    });
    if (!res.ok) throw new Error(`JR East HTTP ${res.status}`);
    const html = await res.text();
    return parseJrEastHtml(html, this.now());
  }
}
