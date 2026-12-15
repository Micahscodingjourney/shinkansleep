import { z } from "zod";
import type { LineId, LineStatus, LineStatusKind } from "../types.js";
import type { FetchLike, StatusProvider } from "./types.js";
import { fetchJson, jstDate } from "./http.js";
import { clean, extractDelayMinutes } from "./text.js";

/**
 * JR West train information (trafficinfo.westjr.co.jp). The official page is a Next.js app that
 * loads one JSON document, /api/v1/trafficinfo.json, with every JR West line. Shinkansen
 * incidents sit under areaTrafficInfos[].dailyData[].placeTrafficInfos[].shinkansenTrafficInfos[].
 * Line ids: 101 = Sanyō Shinkansen, 103 = Hokuriku Shinkansen (JR West section, Jōetsumyōkō–Tsuruga).
 */
export const JR_WEST_URL = "https://trafficinfo.westjr.co.jp/api/v1/trafficinfo.json";

const LINE_IDS: Record<number, LineId> = { 101: "sanyo", 103: "hokuriku" };

const version = z.object({ title: z.string().nullable().optional(), updatedAt: z.string().optional(), body: z.string().nullable().optional() }).passthrough();
const detail = z.object({
  conditionName: z.string().nullable().optional(),
  cause: z.string().nullable().optional(),
  supplementary: z.string().nullable().optional(),
  sections: z.array(z.object({
    conditionName: z.string().nullable().optional(),
    startStation: z.string().nullable().optional(),
    endStation: z.string().nullable().optional(),
  }).passthrough()).nullable().optional(),
  versionDetail: z.array(version).nullable().optional(),
}).passthrough();
const shinkansenInfo = z.object({ id: z.number(), shinkansenTrafficInfoDetails: z.array(detail).nullable().optional() }).passthrough();
export const trafficInfoSchema = z.object({
  createdAt: z.string(),
  areaTrafficInfos: z.array(z.object({
    id: z.number(),
    dailyData: z.array(z.object({
      date: z.string(),
      placeTrafficInfos: z.array(z.object({ shinkansenTrafficInfos: z.array(shinkansenInfo).nullable().optional() }).passthrough()).nullable().optional(),
    }).passthrough()).nullable().optional(),
  }).passthrough()),
});

const RANK: Record<LineStatusKind, number> = { unknown: 0, normal: 1, notice: 2, delayed: 3, suspended: 4 };

/** Map JR West's condition label (e.g. 一部列車遅延, 運転見合わせ, お知らせ) to a kind. */
export function kindOfCondition(condition: string): LineStatusKind {
  const c = condition.trim();
  if (/見合わせ|運転取(り)?やめ|不通/.test(c)) return "suspended";
  if (/遅延|遅れ/.test(c)) return "delayed";
  if (/運休|行先変更|区間/.test(c)) return "notice"; // some trains cancelled / shortened: informational
  if (/平常|通常/.test(c)) return "normal";
  return "notice";
}

function latest<T extends { updatedAt?: string }>(xs: T[]): T | undefined {
  return [...xs].sort((a, b) => (b.updatedAt ?? "").localeCompare(a.updatedAt ?? ""))[0];
}

/**
 * Parse trafficinfo.json into Sanyō and Hokuriku statuses. A line with no incident today is
 * "normal" (that is how the official page shows it). Throws on unexpected shapes.
 */
export function parseJrWest(json: unknown, fetchedAt: Date): LineStatus[] {
  const data = trafficInfoSchema.parse(json);
  const at = fetchedAt.toISOString();
  // Use the operator's own clock for "today" (createdAt is +09:00); fall back to our clock.
  const today = /^\d{4}-\d{2}-\d{2}/.exec(data.createdAt)?.[0] ?? jstDate(fetchedAt);

  const found = new Map<LineId, { kind: LineStatusKind; delay: number | null; texts: string[] }>();
  for (const area of data.areaTrafficInfos) {
    const day = area.dailyData?.find((d) => d.date === today);
    for (const place of day?.placeTrafficInfos ?? []) {
      for (const info of place.shinkansenTrafficInfos ?? []) {
        const line = LINE_IDS[info.id];
        if (!line) continue;
        const acc = found.get(line) ?? { kind: "normal" as LineStatusKind, delay: null as number | null, texts: [] as string[] };
        for (const d of info.shinkansenTrafficInfoDetails ?? []) {
          const conditions = [d.conditionName, ...(d.sections ?? []).map((s) => s.conditionName)].filter((x): x is string => !!x);
          const kind = conditions.map(kindOfCondition).reduce<LineStatusKind>((k, x) => (RANK[x] > RANK[k] ? x : k), "notice");
          const v = latest(d.versionDetail ?? []);
          const title = clean(v?.title ?? d.supplementary ?? d.conditionName ?? "");
          const body = clean(v?.body ?? "");
          if (RANK[kind] > RANK[acc.kind]) acc.kind = kind;
          if (kind === "delayed") {
            const m = extractDelayMinutes(`${title} ${body}`);
            if (m !== null) acc.delay = Math.max(acc.delay ?? 0, m);
          }
          const sections = (d.sections ?? [])
            .filter((s) => s.startStation && s.endStation)
            .map((s) => `${s.startStation}〜${s.endStation}`);
          acc.texts.push([title, sections.length ? `（${[...new Set(sections)].join("、")}）` : ""].join(""));
        }
        found.set(line, acc);
      }
    }
  }

  return (["sanyo", "hokuriku"] as const).map((line) => {
    const f = found.get(line);
    if (!f || (f.kind === "normal" && f.texts.length === 0)) {
      return { line, kind: "normal", delayMinutes: null, message: "Operating normally (JR West)", source: "jrwest", fetchedAt: at };
    }
    const message = f.texts.join(" / ");
    return {
      line,
      kind: f.kind,
      delayMinutes: f.kind === "delayed" ? f.delay : null,
      message: message.length > 280 ? message.slice(0, 277) + "…" : message,
      source: "jrwest",
      fetchedAt: at,
    };
  });
}

export class JrWestProvider implements StatusProvider {
  readonly name = "jrwest";
  readonly lines: readonly LineId[] = ["sanyo", "hokuriku"];

  constructor(
    private readonly fetchImpl: FetchLike = fetch,
    private readonly url: string = JR_WEST_URL,
    private readonly now: () => Date = () => new Date(),
  ) {}

  async fetchStatuses(signal?: AbortSignal): Promise<LineStatus[]> {
    return parseJrWest(await fetchJson(this.fetchImpl, this.url, "JR West", signal), this.now());
  }
}
