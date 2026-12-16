import { load } from "cheerio";
import { JR_EAST_KANTO_LINES, type LineStatus, type LineStatusKind, unknownStatus } from "../types.js";
import { type FetchLike, type StatusProvider, USER_AGENT } from "./types.js";
import { classifyText, clean, extractDelayMinutes } from "./text.js";

export const JR_EAST_KANTO_URL = "https://traininfo.jreast.co.jp/train_info/e/kanto.aspx";

export type JrEastKantoLine = (typeof JR_EAST_KANTO_LINES)[number];

/** "Chūō,Sōbu Line(Local)" -> "chuosobulinelocal": no macrons, case, spaces or punctuation. */
export function normalizeName(s: string): string {
  return s
    .normalize("NFD")
    .replace(/[̀-ͯ]/g, "")
    .toLowerCase()
    .replace(/[^a-z]/g, "");
}

/**
 * Exact (normalized) English row names on the Kanto page. Exact matching on purpose: the plain
 * "Tōkaidō Line" row is the commuter line (never the Shinkansen), and the plain "Chūō Line",
 * "Sōbu Line" and "Jōban Line" rows are long-distance sections we don't offer.
 */
const NAME_TO_LINE: Record<string, JrEastKantoLine> = {
  yamanoteline: "yamanote",
  keihintohokuline: "keihinTohoku",
  keihintohokunegishiline: "keihinTohoku",
  saikyoline: "saikyo",
  shonanshinjukuline: "shonanShinjuku",
  uenotokyoline: "uenoTokyo",
  tokaidoline: "tokaidoLine",
  yokosukaline: "yokosuka",
  chuolinerapidservice: "chuoRapid",
  chuosobulinelocal: "chuoSobuLocal",
  sobulinerapidservice: "sobuRapid",
  keiyoline: "keiyo",
  musashinoline: "musashino",
  nambuline: "nambu",
  nanbuline: "nambu",
  yokohamaline: "yokohamaLine",
  jobanlinerapidservice: "jobanRapid",
  jobanlinelocaltrain: "jobanLocal",
  jobanlinelocal: "jobanLocal",
  utsunomiyaline: "utsunomiya",
  takasakiline: "takasaki",
  tokyomonorail: "tokyoMonorail",
};

/** The page marks each row's status with a class on `.status`. */
const CLASS_KIND: Array<[string, LineStatusKind]> = [
  ["adjust", "suspended"], // 運転見合わせ / "Operation suspended"
  ["delay", "delayed"],
  ["info", "notice"],
  ["normal", "normal"],
];

const SEVERITY: Record<LineStatusKind, number> = { unknown: 0, normal: 1, notice: 2, delayed: 3, suspended: 4 };

interface Row {
  kind: LineStatusKind;
  message: string;
}

function rowKind(statusClass: string, text: string): LineStatusKind {
  const classes = statusClass.split(/\s+/);
  for (const [cls, kind] of CLASS_KIND) if (classes.includes(cls)) return kind;
  return text ? classifyText(text) : "unknown"; // unfamiliar class: fall back to the text
}

/**
 * Parse JR East's English Kanto-area status page (one `.rosenBox` per row; the same line can be
 * listed under several direction headings, and a line can have a disruption row plus an info row).
 * Rows of one line are combined: the most severe kind wins, messages are joined. Lines missing from
 * the page come back "unknown" so the alarm rings at the normal time. Throws if no row is recognized.
 */
export function parseJrEastKantoHtml(html: string, fetchedAt: Date): LineStatus[] {
  const $ = load(html);
  const rows = new Map<JrEastKantoLine, Row[]>();
  $(".rosenBox").each((_, box) => {
    const line = NAME_TO_LINE[normalizeName($(box).find(".rosen_name").first().text())];
    if (!line) return;
    const statusEl = $(box).find(".status").first();
    const message = clean($(box).find(".rosen_infoBox").first().text());
    const kind = rowKind(statusEl.attr("class") ?? "", message);
    const list = rows.get(line) ?? [];
    if (!list.some((r) => r.kind === kind && r.message === message)) list.push({ kind, message });
    rows.set(line, list);
  });
  if (rows.size === 0) throw new Error("JR East Kanto page: no lines recognized (markup changed?)");

  const at = fetchedAt.toISOString();
  return JR_EAST_KANTO_LINES.map((line): LineStatus => {
    const list = rows.get(line);
    if (!list?.length) return unknownStatus(line, "jreast", "Not listed on the JR East Kanto status page", fetchedAt);
    const sorted = [...list].sort((a, b) => SEVERITY[b.kind] - SEVERITY[a.kind]);
    const kind = sorted[0]!.kind;
    // A normal row next to a disruption/notice row adds nothing.
    const texts = sorted.filter((r) => kind === "normal" || r.kind !== "normal").map((r) => r.message).filter(Boolean);
    let message = [...new Set(texts)].join(" / ");
    if (message.length > 400) message = message.slice(0, 397).trimEnd() + "…";
    const disrupted = sorted.filter((r) => r.kind === "delayed" || r.kind === "suspended" || r.kind === "notice");
    const delays = disrupted.map((r) => extractDelayMinutes(r.message)).filter((n): n is number => n !== null);
    return {
      line,
      kind,
      delayMinutes: (kind === "delayed" || kind === "notice") && delays.length ? Math.max(...delays) : null,
      message: message || null,
      source: "jreast",
      fetchedAt: at,
    };
  });
}

/** JR East Tokyo-area (Kanto) commuter lines: Yamanote, Keihin-Tōhoku, Saikyō, Shōnan-Shinjuku, … */
export class JrEastKantoProvider implements StatusProvider {
  readonly name = "jreast-kanto";
  readonly lines = JR_EAST_KANTO_LINES;

  constructor(
    private readonly fetchImpl: FetchLike = fetch,
    private readonly url: string = JR_EAST_KANTO_URL,
    private readonly now: () => Date = () => new Date(),
  ) {}

  async fetchStatuses(signal?: AbortSignal): Promise<LineStatus[]> {
    const res = await this.fetchImpl(this.url, {
      headers: { "User-Agent": USER_AGENT, Accept: "text/html", "Accept-Language": "en" },
      signal,
    });
    if (!res.ok) throw new Error(`JR East Kanto HTTP ${res.status}`);
    return parseJrEastKantoHtml(await res.text(), this.now());
  }
}
