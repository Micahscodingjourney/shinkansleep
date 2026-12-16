import { load } from "cheerio";
import { JR_EAST_KANTO_LINES, type LineStatus, type LineStatusKind, unknownStatus } from "../types.js";
import { type FetchLike, type StatusProvider, USER_AGENT } from "./types.js";
import { classifyText, clean, extractDelayMinutes } from "./text.js";

export const JR_EAST_KANTO_URL = "https://traininfo.jreast.co.jp/train_info/e/kanto.aspx";
/** Per-line page (Japanese). Its 遅延証明書 (delay certificate) table gives delay minutes. */
export const JR_EAST_LINE_PAGE_URL = "https://traininfo.jreast.co.jp/train_info/line.aspx";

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

/** `lineid` of each line's own page on traininfo.jreast.co.jp. */
export const LINE_PAGE_ID: Record<JrEastKantoLine, string> = {
  yamanote: "yamanoteline",
  keihinTohoku: "keihin-tohokuline",
  saikyo: "saikyoline",
  shonanShinjuku: "shonan-shinjukuline",
  uenoTokyo: "ueno-tokyoline",
  tokaidoLine: "tokaidoline",
  yokosuka: "yokosukaline",
  chuoRapid: "chuoline_rapidservice",
  chuoSobuLocal: "chuo_sobuline_local",
  sobuRapid: "sobuline_rapidservice",
  keiyo: "keiyoline",
  musashino: "musashinoline",
  nambu: "nambuline",
  yokohamaLine: "yokohamaline",
  jobanRapid: "jobanline_rapidservice",
  jobanLocal: "jobanline_local",
  utsunomiya: "utsunomiyaline",
  takasaki: "takasakiline",
  tokyoMonorail: "monorail",
};

/**
 * Index of the delay-certificate time band for a moment, in Japan time:
 * 0 = first train–7:00, 1 = 7–10, 2 = 10–16, 3 = 16–21, 4 = 21:00–last train (and after midnight).
 */
export function certificateBand(at: Date): number {
  const h = (at.getUTCHours() + 9) % 24;
  if (h < 4) return 4; // still the previous service day's last band
  if (h < 7) return 0;
  if (h < 10) return 1;
  if (h < 16) return 2;
  if (h < 21) return 3;
  return 4;
}

/**
 * Today's delay-certificate minutes for the current time band, from a line page
 * (e.g. "30分" -> 30, "61分以上" -> 61). null when that band has no certificate ("-"),
 * is not issued yet ("準備中"), or the table is missing. JR East issues these for delays
 * of 5+ minutes and updates the current band during the day.
 */
export function parseDelayCertificate(html: string, at: Date): number | null {
  const $ = load(html);
  const table = $("table").filter((_, t) => /遅延証明書の表/.test($(t).find("caption").text())).first();
  if (!table.length) return null;
  const cells = table.find("tbody tr").first().find("td");
  const cell = cells.eq(certificateBand(at));
  if (!cell.length) return null;
  const m = clean(cell.text()).match(/(\d+)\s*分/);
  return m ? parseInt(m[1]!, 10) : null;
}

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
    private readonly linePageUrl: string = JR_EAST_LINE_PAGE_URL,
  ) {}

  async fetchStatuses(signal?: AbortSignal): Promise<LineStatus[]> {
    const res = await this.fetchImpl(this.url, {
      headers: { "User-Agent": USER_AGENT, Accept: "text/html", "Accept-Language": "en" },
      signal,
    });
    if (!res.ok) throw new Error(`JR East Kanto HTTP ${res.status}`);
    const fetchedAt = this.now();
    const statuses = parseJrEastKantoHtml(await res.text(), fetchedAt);
    // The overview rarely states minutes, so for delayed lines read the line page's delay
    // certificate. Best effort: a failure just leaves the minutes unknown (alarm stays on time).
    await Promise.all(
      statuses.map(async (s) => {
        if (s.kind !== "delayed" || s.delayMinutes !== null) return;
        const minutes = await this.certificateMinutes(s.line as JrEastKantoLine, fetchedAt, signal).catch(() => null);
        if (minutes !== null) {
          s.delayMinutes = minutes;
          s.message = `${s.message ?? "Delayed"} (JR East delay certificate: up to ${minutes} min in this time band)`;
        }
      }),
    );
    return statuses;
  }

  private async certificateMinutes(line: JrEastKantoLine, at: Date, signal?: AbortSignal): Promise<number | null> {
    const u = new URL(this.linePageUrl);
    u.searchParams.set("gid", "1");
    u.searchParams.set("lineid", LINE_PAGE_ID[line]);
    const res = await this.fetchImpl(u.toString(), {
      headers: { "User-Agent": USER_AGENT, Accept: "text/html", "Accept-Language": "ja" },
      signal,
    });
    if (!res.ok) return null;
    return parseDelayCertificate(await res.text(), at);
  }
}
