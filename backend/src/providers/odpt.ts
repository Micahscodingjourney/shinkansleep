import { type LineId, type LineStatus, type LineStatusKind, PRIVATE_LINES, SUBWAY_LINES } from "../types.js";
import { type FetchLike, type StatusProvider, USER_AGENT } from "./types.js";
import { classifyText, clean, extractDelayMinutes } from "./text.js";

export const ODPT_URL = "https://api.odpt.org/api/v4/odpt:TrainInformation";
/** Keyless public endpoint (operators that publish openly, e.g. Toei). */
export const ODPT_PUBLIC_URL = "https://api-public.odpt.org/api/v4/odpt:TrainInformation";

/** Map an `odpt:railway` id to a line, e.g. "odpt.Railway:JR-East.TohokuShinkansen". */
const SHINKANSEN_MAP: Array<[RegExp, LineId]> = [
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

/** Commuter railways by exact operator.railway id (anchored, so "Tokaido" never hits "TokaidoShinkansen"). */
const COMMUTER_IDS: Record<string, LineId> = {
  // Tokyo Metro
  "TokyoMetro.Ginza": "metroGinza",
  "TokyoMetro.Marunouchi": "metroMarunouchi",
  "TokyoMetro.MarunouchiBranch": "metroMarunouchi",
  "TokyoMetro.Hibiya": "metroHibiya",
  "TokyoMetro.Tozai": "metroTozai",
  "TokyoMetro.Chiyoda": "metroChiyoda",
  "TokyoMetro.Yurakucho": "metroYurakucho",
  "TokyoMetro.Hanzomon": "metroHanzomon",
  "TokyoMetro.Namboku": "metroNamboku",
  "TokyoMetro.Fukutoshin": "metroFukutoshin",
  // Toei
  "Toei.Asakusa": "toeiAsakusa",
  "Toei.Mita": "toeiMita",
  "Toei.Shinjuku": "toeiShinjuku",
  "Toei.Oedo": "toeiOedo",
  // Yokohama <-> Tokyo private lines
  "Tokyu.Toyoko": "tokyuToyoko",
  "Tokyu.Meguro": "tokyuMeguro",
  "Tokyu.DenEnToshi": "tokyuDenEnToshi",
  "Keikyu.Main": "keikyuMain",
  "YokohamaMinatomirai.Minatomirai": "minatomirai",
  "MinatoMirai.MinatoMirai": "minatomirai",
  "Sotetsu.Main": "sotetsuMain",
  "YokohamaMunicipal.Blue": "yokohamaBlue",
  // JR East Tokyo area (ODPT members' data; the Kanto page provider is the primary source)
  "JR-East.Yamanote": "yamanote",
  "JR-East.KeihinTohokuNegishi": "keihinTohoku",
  "JR-East.SaikyoKawagoe": "saikyo",
  "JR-East.ShonanShinjuku": "shonanShinjuku",
  "JR-East.UenoTokyo": "uenoTokyo",
  "JR-East.Tokaido": "tokaidoLine",
  "JR-East.Yokosuka": "yokosuka",
  "JR-East.ChuoRapid": "chuoRapid",
  "JR-East.ChuoSobuLocal": "chuoSobuLocal",
  "JR-East.SobuRapid": "sobuRapid",
  "JR-East.Keiyo": "keiyo",
  "JR-East.Musashino": "musashino",
  "JR-East.Nambu": "nambu",
  "JR-East.Yokohama": "yokohamaLine",
  "JR-East.JobanRapid": "jobanRapid",
  "JR-East.JobanLocal": "jobanLocal",
  "JR-East.Utsunomiya": "utsunomiya",
  "JR-East.Takasaki": "takasaki",
  "TokyoMonorail.HanedaAirport": "tokyoMonorail",
};
const COMMUTER_LOOKUP = new Map(Object.entries(COMMUTER_IDS).map(([k, v]) => [k.toLowerCase(), v]));

/** Every line ODPT can report. */
export const ODPT_LINES: readonly LineId[] = [...new Set([...SHINKANSEN_MAP.map(([, l]) => l), ...Object.values(COMMUTER_IDS)])];
/** Lines the keyless public endpoint can report: subway and private lines only. */
export const ODPT_PUBLIC_LINES: readonly LineId[] = [...SUBWAY_LINES, ...PRIVATE_LINES];

export function railwayToLine(railway: string): LineId | null {
  const id = railway.replace(/^odpt\.Railway:/i, "").toLowerCase();
  const commuter = COMMUTER_LOOKUP.get(id);
  if (commuter) return commuter;
  for (const [re, line] of SHINKANSEN_MAP) if (re.test(railway)) return line;
  return null;
}

const SEVERITY: Record<LineStatusKind, number> = { unknown: 0, normal: 1, notice: 2, delayed: 3, suspended: 4 };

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
    if (!line) continue;
    const status = pick(raw["odpt:trainInformationStatus"]);
    const text = pick(raw["odpt:trainInformationText"]);
    const message = clean([status, text].filter(Boolean).join(" — "));
    const kind = message ? classifyText(message) : "unknown";
    // Several entries can map to one line (e.g. Marunouchi + its branch): the most severe wins.
    const prev = out.get(line);
    if (prev && SEVERITY[prev.kind] >= SEVERITY[kind]) continue;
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

/**
 * ODPT (Public Transportation Open Data Center) train information.
 * - keyed: api.odpt.org with ODPT_CONSUMER_KEY (free developer registration), every operator the key can see.
 * - public: api-public.odpt.org, no key, operators that publish openly (subway / private lines only).
 */
export class OdptProvider implements StatusProvider {
  readonly name: string;
  readonly lines: readonly LineId[];

  constructor(
    private readonly consumerKey: string | null,
    private readonly fetchImpl: FetchLike = fetch,
    private readonly url: string = consumerKey ? ODPT_URL : ODPT_PUBLIC_URL,
    private readonly now: () => Date = () => new Date(),
  ) {
    this.name = consumerKey ? "odpt" : "odpt-public";
    this.lines = consumerKey ? ODPT_LINES : ODPT_PUBLIC_LINES;
  }

  async fetchStatuses(signal?: AbortSignal): Promise<LineStatus[]> {
    const u = new URL(this.url);
    if (this.consumerKey) u.searchParams.set("acl:consumerKey", this.consumerKey);
    const res = await this.fetchImpl(u.toString(), { headers: { "User-Agent": USER_AGENT, Accept: "application/json" }, signal });
    if (!res.ok) throw new Error(`ODPT HTTP ${res.status}`);
    const lines = new Set(this.lines);
    const statuses = parseOdpt(await res.json(), this.now());
    // Same source label either way; only report lines this instance owns.
    return statuses.filter((s) => lines.has(s.line));
  }
}
