/**
 * Wave 3 (report): Tokyo Metro, Toei and private-line fares from ODPT `odpt:RailwayFare` (ODPT API v4).
 *
 * `odpt:RailwayFare` objects look like
 *   { "@type": "odpt:RailwayFare", "odpt:operator": "odpt.Operator:TokyoMetro",
 *     "odpt:fromStation": "odpt.Station:TokyoMetro.Ginza.Shibuya", "odpt:toStation": "odpt.Station:TokyoMetro.Ginza.Ueno",
 *     "odpt:ticketFare": 210, "odpt:icCardFare": 209, "odpt:childTicketFare": 110, "odpt:childIcCardFare": 104 }
 * We ask for one `odpt:fromStation` at a time (a few hundred objects) and pick the cheapest match for the
 * destination. ODPT has no commuter-pass prices: those come from the operators' published fare-band tables
 * below (keyed by the ticket fare), marked `estimate: true`.
 *
 * Fails soft: an unknown shape, HTTP error or missing key yields no option, never a thrown request.
 */
import { POSITION_STATIONS } from "../positions/stations.js";
import { type FetchLike, USER_AGENT } from "../providers/types.js";
import { passFromMonthly } from "./jr.js";
import type { CommuterPassJson, FareOperator } from "./types.js";

export const ODPT_API = "https://api.odpt.org/api/v4";
export const ODPT_PUBLIC_API = "https://api-public.odpt.org/api/v4";

export interface OdptFareOperator {
  id: string;
  operator: FareOperator;
  /** Needs ODPT_CONSUMER_KEY (api.odpt.org); else the keyless public centre. */
  keyed: boolean;
  /** ODPT railway name (after the operator) → app line id. */
  railways: Record<string, string>;
  /** Hand-entered 1-month commuter pass by adult ticket fare (yen), or null when we have none. */
  passByTicketFare: Record<number, number> | null;
  passTableVersion: string | null;
}

/** Station order of the private lines, copied from `StationCatalog.sequences` (test/fares.test.ts keeps them equal). */
export const PRIVATE_STATIONS: Record<string, readonly string[]> = {
  tokyuToyoko: ["shibuya", "daikanyama", "naka-meguro", "yutenji", "gakugei-daigaku", "toritsu-daigaku", "jiyugaoka", "den-en-chofu", "tamagawa", "musashi-kosugi", "motosumiyoshi", "hiyoshi", "tsunashima", "okurayama", "kikuna", "myorenji", "hakuraku", "tammachi", "yokohama"],
  tokyuMeguro: ["meguro", "fudomae", "musashi-koyama", "ookayama", "den-en-chofu", "tamagawa", "musashi-kosugi", "motosumiyoshi", "hiyoshi", "shin-tsunashima", "shin-yokohama"],
  tokyuDenEnToshi: ["shibuya", "ikejiri-ohashi", "sangen-jaya", "komazawa-daigaku", "yoga", "futako-tamagawa", "takatsu", "mizonokuchi", "saginuma", "tama-plaza", "azamino", "aobadai", "nagatsuta", "chuo-rinkan"],
  keikyuMain: ["sengakuji", "shinagawa", "kitashinagawa", "aomono-yokocho", "heiwajima", "keikyu-kamata", "keikyu-kawasaki", "kanagawa-shimmachi", "yokohama", "hinodecho", "kamiooka", "kanazawa-bunko", "kanazawa-hakkei", "yokosuka-chuo", "horinouchi", "uraga"],
  minatomirai: ["yokohama", "shin-takashima", "minatomirai", "bashamichi", "nihon-odori", "motomachi-chukagai"],
  sotetsuMain: ["yokohama", "nishi-yokohama", "hoshikawa", "futamata-gawa", "kibogaoka", "seya", "yamato", "sagamino", "ebina"],
  yokohamaBlue: ["azamino", "center-kita", "center-minami", "shin-yokohama", "kishine-koen", "mitsuzawa-kamicho", "yokohama", "takashimacho", "sakuragicho", "kannai", "isezakichojamachi", "kamiooka", "totsuka", "shonandai"],
};

export const SUBWAY_PASS_TABLE_VERSION = "tokyo-subway-2026-estimate";

/**
 * 1-month commuter passes (通勤定期) by ticket fare. Hand-entered from the operators' fare pages as best we could
 * (not reachable from the dev container): the owner should verify; the app shows "about ¥".
 */
const METRO_PASS: Record<number, number> = { 180: 6600, 210: 7880, 260: 9590, 300: 11430, 330: 12660 };
const TOEI_PASS: Record<number, number> = { 180: 6630, 220: 8300, 280: 10500, 330: 12700, 380: 14500 };

export const ODPT_FARE_OPERATORS: readonly OdptFareOperator[] = [
  {
    id: "tokyo-metro",
    operator: "TokyoMetro",
    keyed: true,
    railways: { Ginza: "metroGinza", Marunouchi: "metroMarunouchi", Hibiya: "metroHibiya", Tozai: "metroTozai", Chiyoda: "metroChiyoda", Yurakucho: "metroYurakucho", Hanzomon: "metroHanzomon", Namboku: "metroNamboku", Fukutoshin: "metroFukutoshin" },
    passByTicketFare: METRO_PASS,
    passTableVersion: SUBWAY_PASS_TABLE_VERSION,
  },
  {
    id: "toei",
    operator: "Toei",
    keyed: false,
    railways: { Asakusa: "toeiAsakusa", Mita: "toeiMita", Shinjuku: "toeiShinjuku", Oedo: "toeiOedo" },
    passByTicketFare: TOEI_PASS,
    passTableVersion: SUBWAY_PASS_TABLE_VERSION,
  },
  { id: "tokyu", operator: "Tokyu", keyed: true, railways: { Toyoko: "tokyuToyoko", Meguro: "tokyuMeguro", DenEnToshi: "tokyuDenEnToshi" }, passByTicketFare: null, passTableVersion: null },
  { id: "keikyu", operator: "Keikyu", keyed: true, railways: { Main: "keikyuMain" }, passByTicketFare: null, passTableVersion: null },
  { id: "sotetsu", operator: "Sotetsu", keyed: true, railways: { Main: "sotetsuMain" }, passByTicketFare: null, passTableVersion: null },
  { id: "yokohama-municipal", operator: "YokohamaMunicipal", keyed: false, railways: { Blue: "yokohamaBlue" }, passByTicketFare: null, passTableVersion: null },
  { id: "minatomirai", operator: "YokohamaMinatomirai", keyed: true, railways: { Minatomirai: "minatomirai" }, passByTicketFare: null, passTableVersion: null },
];

/** Catalog station order for an app line (subway from the positions table, private lines from above). */
export function stationsOf(line: string): readonly string[] {
  return (POSITION_STATIONS as Record<string, readonly string[]>)[line] ?? PRIVATE_STATIONS[line] ?? [];
}

/** The operator's app lines that stop at `station`, with their ODPT railway names. */
export function railwaysAt(op: OdptFareOperator, station: string): Array<{ railway: string; line: string }> {
  return Object.entries(op.railways)
    .filter(([, line]) => stationsOf(line).includes(station))
    .map(([railway, line]) => ({ railway, line }));
}

/** "akasaka-mitsuke" → ["AkasakaMitsuke"]; Hepburn m-before-b/m/p also tried as n ("Nihombashi", "Nihonbashi"). */
export function odptNameCandidates(slug: string): string[] {
  const camel = slug
    .split("-")
    .filter(Boolean)
    .map((p) => p[0]!.toUpperCase() + p.slice(1))
    .join("");
  return [...new Set([camel, camel.replace(/m(?=[bmp])/g, "n")])];
}

/** Spelling-insensitive key: "odpt.Station:Toei.Asakusa.Nihonbashi" and "nihombashi" both → "nihombashi". */
export function stationKey(s: string): string {
  const last = s.slice(s.lastIndexOf(".") + 1);
  return last
    .toLowerCase()
    .replace(/[^a-z0-9]/g, "")
    .replace(/n(?=[bmp])/g, "m")
    .replace(/o[ou]/g, "o");
}

type Obj = Record<string, unknown>;
const isObj = (v: unknown): v is Obj => typeof v === "object" && v !== null && !Array.isArray(v);
const yen = (v: unknown): number | null => (typeof v === "number" && Number.isFinite(v) && v > 0 && v < 100_000 ? Math.round(v) : null);

export interface OdptFare {
  ticketFare: number;
  icFare: number;
}

/**
 * The cheapest adult fare in an `odpt:RailwayFare` array whose `odpt:toStation` is `to` (catalog slug).
 * Missing IC fare falls back to the ticket fare. Null when nothing matches.
 */
export function pickFare(items: unknown, to: string): OdptFare | null {
  if (!Array.isArray(items)) return null;
  const want = stationKey(to);
  let best: OdptFare | null = null;
  for (const raw of items) {
    if (!isObj(raw)) continue;
    const toStation = raw["odpt:toStation"];
    if (typeof toStation !== "string" || stationKey(toStation) !== want) continue;
    const ticket = yen(raw["odpt:ticketFare"]);
    const ic = yen(raw["odpt:icCardFare"]) ?? ticket;
    if (ticket === null || ic === null) continue;
    if (!best || ic < best.icFare) best = { ticketFare: ticket, icFare: ic };
  }
  return best;
}

/** Commuter pass for an ODPT fare from the operator's table, null when there is none. */
export function odptPass(op: OdptFareOperator, ticketFare: number): CommuterPassJson | null {
  const m1 = op.passByTicketFare?.[ticketFare];
  return m1 ? passFromMonthly(m1) : null;
}

/** GET odpt:RailwayFare for one `fromStation` id. Throws on HTTP errors (the service catches). */
export async function fetchRailwayFares(fetchImpl: FetchLike, op: OdptFareOperator, fromStationId: string, consumerKey: string | null, signal?: AbortSignal): Promise<unknown> {
  const u = new URL(`${op.keyed ? ODPT_API : ODPT_PUBLIC_API}/odpt:RailwayFare`);
  u.searchParams.set("odpt:fromStation", fromStationId);
  if (op.keyed && consumerKey) u.searchParams.set("acl:consumerKey", consumerKey);
  const res = await fetchImpl(u.toString(), { headers: { "User-Agent": USER_AGENT, Accept: "application/json" }, signal });
  if (!res.ok) throw new Error(`ODPT RailwayFare HTTP ${res.status}`);
  return (await res.json()) as unknown;
}
