import { load } from "cheerio";
import type { LineId, LineStatus, LineStatusKind } from "../types.js";
import { unknownStatus } from "../types.js";
import { fetchJson } from "./http.js";
import { classifyText, clean, extractDelayMinutes } from "./text.js";
import { type FetchLike, type StatusProvider, USER_AGENT } from "./types.js";

/**
 * Yokohama ⇄ Tokyo private railways that ODPT does not publish: each operator's own official
 * status feed. All of them only post disruptions of 10–15+ minutes, so "normal" means
 * "no delay worth shifting an alarm for".
 */

export const TOKYU_URL = "https://www.tokyu.co.jp/unten/unten2.json";
export const KEIKYU_URL = "https://unkou.keikyu.co.jp/";
export const SOTETSU_URL = "https://cdn.sotetsu.co.jp/unkou/dat/train_status1_v2.json";
export const MINATOMIRAI_URL = "https://www.mm21railway.co.jp/";

function status(line: LineId, kind: LineStatusKind, message: string, source: string, at: Date): LineStatus {
  return {
    line,
    kind,
    delayMinutes: kind === "delayed" || kind === "notice" ? extractDelayMinutes(message) : null,
    message: message || null,
    source,
    fetchedAt: at.toISOString(),
  };
}

/** Free text from an operator that has already said "something is going on": never "normal". */
function disruptedKind(text: string): LineStatusKind {
  const k = classifyText(text);
  return k === "normal" || k === "unknown" ? "notice" : k;
}

async function fetchText(fetchImpl: FetchLike, url: string, label: string, signal?: AbortSignal): Promise<string> {
  const res = await fetchImpl(url, { headers: { "User-Agent": USER_AGENT, Accept: "text/html" }, signal });
  if (!res.ok) throw new Error(`${label} HTTP ${res.status}`);
  return res.text();
}

// MARK: Tōkyū

/** Key in unten2.json → line. (Tōkyū also runs Ōimachi, Ikegami, etc.; we only offer these three.) */
const TOKYU_KEYS: Array<[string, LineId]> = [
  ["ty", "tokyuToyoko"],
  ["mg", "tokyuMeguro"],
  ["dt", "tokyuDenEnToshi"],
];

/**
 * Tōkyū's own site feed (what tokyu.co.jp's status widget reads). Per line: `check_xx` is
 * "<transfer flag>,<status>" with status 0 = normal, 2 = suspended, 1/3 = "運行情報あり"
 * (delay or notice: decided from the text in `unten_xx`).
 */
export function parseTokyu(json: unknown, at: Date): LineStatus[] {
  if (!json || typeof json !== "object") throw new Error("Tokyu: expected an object");
  const o = json as Record<string, unknown>;
  const out: LineStatus[] = [];
  for (const [key, line] of TOKYU_KEYS) {
    const check = o[`check_${key}`];
    const text = clean(String(o[`unten_${key}`] ?? ""));
    if (typeof check !== "string") {
      out.push(unknownStatus(line, "tokyu", "Not in Tōkyū's status feed", at));
      continue;
    }
    const code = check.split(",")[1]?.trim();
    const kind: LineStatusKind =
      code === "0" ? "normal" : code === "2" ? "suspended" : code === "1" || code === "3" ? disruptedKind(text) : text ? classifyText(text) : "unknown";
    out.push(status(line, kind, text, "tokyu", at));
  }
  if (out.every((s) => s.kind === "unknown")) throw new Error("Tokyu: no lines in feed (format changed?)");
  return out;
}

// MARK: Keikyū

/** Keikyū's status page: one sentence for the whole network in #railway-map-text-info. */
export function parseKeikyu(html: string, at: Date): LineStatus[] {
  const $ = load(html);
  const text = clean($("#railway-map-text-info").first().text());
  if (!text) throw new Error("Keikyu: status text not found (markup changed?)");
  return [status("keikyuMain", classifyText(text), text, "keikyu", at)];
}

// MARK: Sōtetsu

interface SotetsuItem {
  MSG?: string;
  MSG2?: string;
  IRREGULAR?: boolean;
  E_STATUS?: string;
  E_CAUSE?: string;
}

/** Sōtetsu's own feed (what sotetsu.co.jp/train/status reads): `[{ IRREGULAR, MSG, … }]`. */
export function parseSotetsu(json: unknown, at: Date): LineStatus[] {
  if (!Array.isArray(json)) throw new Error("Sotetsu: expected an array");
  const item = json[0] as SotetsuItem | undefined;
  if (!item || typeof item.MSG !== "string") throw new Error("Sotetsu: no status item");
  const text = clean([item.MSG, item.MSG2].filter(Boolean).join(" "));
  const kind = item.IRREGULAR === true ? disruptedKind(`${item.E_STATUS ?? ""} ${text}`) : classifyText(text);
  return [status("sotetsuMain", kind, text, "sotetsu", at)];
}

// MARK: Minatomirai

/** Minatomirai Line home page: `#nowService` holds a status box whose class is "normal" when all is well. */
export function parseMinatomirai(html: string, at: Date): LineStatus[] {
  const $ = load(html);
  const box = $("#nowService").first();
  if (!box.length) throw new Error("Minatomirai: #nowService not found (markup changed?)");
  const text = clean(box.find(".info").first().text() || box.text().replace("遅延証明書", ""));
  if (!text) throw new Error("Minatomirai: empty status");
  const isNormalBox = box.children("div").first().hasClass("normal");
  const kind = isNormalBox && classifyText(text) === "normal" ? "normal" : isNormalBox ? classifyText(text) : disruptedKind(text);
  return [status("minatomirai", kind, text, "minatomirai", at)];
}

// MARK: Provider

type Source = {
  name: string;
  lines: LineId[];
  load: (f: FetchLike, at: Date, signal?: AbortSignal) => Promise<LineStatus[]>;
};

const SOURCES: Source[] = [
  { name: "tokyu", lines: TOKYU_KEYS.map(([, l]) => l), load: async (f, at, s) => parseTokyu(await fetchJson(f, TOKYU_URL, "Tokyu", s), at) },
  { name: "keikyu", lines: ["keikyuMain"], load: async (f, at, s) => parseKeikyu(await fetchText(f, KEIKYU_URL, "Keikyu", s), at) },
  { name: "sotetsu", lines: ["sotetsuMain"], load: async (f, at, s) => parseSotetsu(await fetchJson(f, SOTETSU_URL, "Sotetsu", s), at) },
  { name: "minatomirai", lines: ["minatomirai"], load: async (f, at, s) => parseMinatomirai(await fetchText(f, MINATOMIRAI_URL, "Minatomirai", s), at) },
];

/**
 * Tōkyū (Tōyoko, Meguro, Den-en-toshi), Keikyū, Sōtetsu and Minatomirai, from each operator's
 * own site. One operator failing only makes its own lines "unknown" (alarm rings on time).
 */
export class PrivateRailProvider implements StatusProvider {
  readonly name = "private-rail";
  readonly lines: readonly LineId[] = SOURCES.flatMap((s) => s.lines);

  constructor(
    private readonly fetchImpl: FetchLike = fetch,
    private readonly now: () => Date = () => new Date(),
    private readonly logger: Pick<Console, "warn"> = console,
  ) {}

  async fetchStatuses(signal?: AbortSignal): Promise<LineStatus[]> {
    const at = this.now();
    const results = await Promise.all(
      SOURCES.map(async (src) => {
        try {
          return await src.load(this.fetchImpl, at, signal);
        } catch (err) {
          this.logger.warn(`[private-rail] ${src.name} failed: ${(err as Error)?.message ?? err}`);
          return src.lines.map((l) => unknownStatus(l, src.name, "Status source temporarily unavailable; alarm stays at normal time.", at));
        }
      }),
    );
    const out = results.flat();
    if (out.every((s) => s.kind === "unknown")) throw new Error("private-rail: every operator failed");
    return out;
  }
}
