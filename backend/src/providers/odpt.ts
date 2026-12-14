import type { LineId, LineStatus } from "../types.js";
import { type FetchLike, type StatusProvider, USER_AGENT } from "./types.js";
import { classifyText, clean, extractDelayMinutes } from "./text.js";

export const ODPT_URL = "https://api.odpt.org/api/v4/odpt:TrainInformation";

/** Map an `odpt:railway` id to a line, e.g. "odpt.Railway:JR-East.TohokuShinkansen". */
const RAILWAY_MAP: Array<[RegExp, LineId]> = [
  [/TohokuShinkansen/i, "tohoku"],
  [/YamagataShinkansen/i, "yamagata"],
  [/AkitaShinkansen/i, "akita"],
  [/JoetsuShinkansen/i, "joetsu"],
  [/HokurikuShinkansen/i, "hokuriku"],
  [/HokkaidoShinkansen/i, "hokkaido"],
  [/TokaidoShinkansen/i, "tokaido"],
  [/SanyoShinkansen/i, "sanyo"],
  [/NishiKyushuShinkansen/i, "nishiKyushu"],
  [/KyushuShinkansen/i, "kyushu"],
];

export function railwayToLine(railway: string): LineId | null {
  for (const [re, line] of RAILWAY_MAP) if (re.test(railway)) return line;
  return null;
}

type MultiLang = string | { en?: string; ja?: string } | undefined;
interface OdptTrainInformation {
  "odpt:railway"?: string;
  "odpt:trainInformationStatus"?: MultiLang;
  "odpt:trainInformationText"?: MultiLang;
  "dc:date"?: string;
}

function pick(v: MultiLang): string {
  if (!v) return "";
  if (typeof v === "string") return v;
  return v.en ?? v.ja ?? "";
}

export function parseOdpt(items: unknown, fetchedAt: Date): LineStatus[] {
  if (!Array.isArray(items)) throw new Error("ODPT: expected an array");
  const out = new Map<LineId, LineStatus>();
  for (const raw of items as OdptTrainInformation[]) {
    const line = raw["odpt:railway"] ? railwayToLine(raw["odpt:railway"]) : null;
    if (!line || out.has(line)) continue;
    const status = pick(raw["odpt:trainInformationStatus"]);
    const text = pick(raw["odpt:trainInformationText"]);
    const message = clean([status, text].filter(Boolean).join(" — "));
    const kind = message ? classifyText(message) : "unknown";
    out.set(line, {
      line,
      kind,
      delayMinutes: kind === "delayed" || kind === "notice" ? extractDelayMinutes(message) : null,
      message: message || null,
      source: "odpt",
      fetchedAt: fetchedAt.toISOString(),
    });
  }
  return [...out.values()];
}

/** Open Data Challenge / ODPT train information. Only enabled when ODPT_CONSUMER_KEY is set. */
export class OdptProvider implements StatusProvider {
  readonly name = "odpt";
  // ODPT coverage of Shinkansen varies; we accept whatever lines it reports.
  readonly lines: readonly LineId[] = RAILWAY_MAP.map(([, l]) => l);

  constructor(
    private readonly consumerKey: string,
    private readonly fetchImpl: FetchLike = fetch,
    private readonly url: string = ODPT_URL,
    private readonly now: () => Date = () => new Date(),
  ) {}

  async fetchStatuses(signal?: AbortSignal): Promise<LineStatus[]> {
    const u = new URL(this.url);
    u.searchParams.set("acl:consumerKey", this.consumerKey);
    const res = await this.fetchImpl(u.toString(), { headers: { "User-Agent": USER_AGENT, Accept: "application/json" }, signal });
    if (!res.ok) throw new Error(`ODPT HTTP ${res.status}`);
    return parseOdpt(await res.json(), this.now());
  }
}
