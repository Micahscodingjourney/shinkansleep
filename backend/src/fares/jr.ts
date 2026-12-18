/**
 * Wave 3 (report): JR East fares from a documented fare-band table (no API publishes JR East fares).
 *
 * How a JR fare is made (JR East 旅客営業規則, simplified for the Tokyo 大都市近郊区間):
 *  1. Inside the Tokyo suburban area the fare is always computed on the SHORTEST route in operating
 *     kilometres (営業キロ), whichever way the rider actually travels (規則 §156/157). We run Dijkstra over
 *     the km graph below.
 *  2. The kilometres (rounded UP to a whole km) pick a band in `JR_FARE_BANDS`, which gives the paper and
 *     IC fares and a 1-month commuter-pass price; 3- and 6-month passes follow JR East's usual multipliers.
 *
 * Caveats (also in docs/API.md, and every JR option says `estimate: true`):
 *  - Kilometres are the published 営業キロ of each station as best we could enter them by hand
 *    (rounded to 0.1 km); a few suburban stations may be off by a few hundred metres.
 *  - The March 2026 JR East revision folded the cheaper 電車特定区間 / 山手線内 fares into the 幹線 table.
 *    `JR_FARE_BANDS` is a hand-entered approximation of that 幹線 table and its commuter passes; the owner
 *    should check it against JR East's published table before relying on exact yen. The app shows "about ¥".
 *  - Special rules we ignore: 選択乗車, the Shinagawa–Tsurumi 品鶴線 special km, 特定運賃.
 */
import type { CommuterPassJson } from "./types.js";
import { floor10 } from "./types.js";

export const JR_TABLE_VERSION = "jreast-kansen-2026-03-estimate";

/** One physical JR line: stations in order with operating km from the line's origin. */
export interface KmChain {
  name: string;
  stations: ReadonlyArray<readonly [string, number]>;
}

/**
 * Operating km (営業キロ) along each physical line. Station ids are the app's `StationCatalog` slugs and must
 * cover every JR East station in `POSITION_STATIONS` (test/fares.test.ts checks it).
 */
export const JR_KM_CHAINS: readonly KmChain[] = [
  {
    name: "Tōkaidō main (Tokyo–Atami)",
    stations: [
      ["tokyo", 0], ["yurakucho", 0.8], ["shimbashi", 1.9], ["hamamatsucho", 3.1], ["tamachi", 4.6], ["takanawa-gateway", 5.9],
      ["shinagawa", 6.8], ["oimachi", 9.2], ["kamata", 14.4], ["kawasaki", 18.2], ["tsurumi", 21.7], ["higashi-kanagawa", 27.0],
      ["yokohama", 28.8], ["hodogaya", 31.8], ["higashi-totsuka", 36.7], ["totsuka", 40.9], ["ofuna", 46.5], ["fujisawa", 51.1],
      ["chigasaki", 58.6], ["hiratsuka", 63.8], ["odawara", 83.9], ["atami", 104.6],
    ],
  },
  {
    // Shinagawa–Tsurumi freight line used by the Yokosuka and Shōnan-Shinjuku trains (legally the Tōkaidō main line).
    name: "Hinkaku line (Shinagawa–Tsurumi)",
    stations: [["shinagawa", 0], ["nishi-oi", 3.6], ["musashi-kosugi", 10.0], ["shin-kawasaki", 12.7], ["tsurumi", 17.8]],
  },
  {
    name: "Negishi line (Yokohama–Ōfuna)",
    stations: [["yokohama", 0], ["sakuragicho", 2.0], ["kannai", 3.0], ["ishikawacho", 3.8], ["isogo", 9.1], ["hongodai", 16.0], ["ofuna", 22.1]],
  },
  {
    name: "Yokosuka line (Ōfuna–Kurihama)",
    stations: [["ofuna", 0], ["kamakura", 4.5], ["zushi", 8.4], ["yokosuka", 15.9], ["kurihama", 23.9]],
  },
  {
    name: "Yamanote line (Shinagawa–Tabata)",
    stations: [
      ["shinagawa", 0], ["osaki", 2.0], ["gotanda", 2.9], ["meguro", 4.1], ["ebisu", 5.6], ["shibuya", 7.2], ["harajuku", 8.4],
      ["yoyogi", 9.9], ["shinjuku", 10.6], ["shin-okubo", 11.9], ["takadanobaba", 13.3], ["mejiro", 14.2], ["ikebukuro", 15.4],
      ["otsuka", 17.2], ["sugamo", 18.3], ["komagome", 19.0], ["tabata", 20.6],
    ],
  },
  {
    name: "Chūō main (Tokyo–Takao)",
    stations: [
      ["tokyo", 0], ["kanda", 1.3], ["ochanomizu", 2.6], ["suidobashi", 3.4], ["iidabashi", 4.3], ["ichigaya", 5.8], ["yotsuya", 6.6],
      ["shinanomachi", 7.9], ["sendagaya", 8.6], ["yoyogi", 9.6], ["shinjuku", 10.3], ["okubo", 11.7], ["higashi-nakano", 12.8],
      ["nakano", 14.7], ["koenji", 16.1], ["asagaya", 17.3], ["ogikubo", 18.7], ["nishi-ogikubo", 20.6], ["kichijoji", 22.5],
      ["mitaka", 24.1], ["musashi-sakai", 25.7], ["kokubunji", 31.4], ["nishi-kokubunji", 32.8], ["tachikawa", 37.5],
      ["hachioji", 47.4], ["takao", 53.1],
    ],
  },
  {
    name: "Sōbu main, Ochanomizu branch (Ochanomizu–Kinshichō)",
    stations: [["ochanomizu", 0], ["akihabara", 0.9], ["asakusabashi", 2.0], ["ryogoku", 2.8], ["kinshicho", 4.3]],
  },
  {
    name: "Sōbu main (Tokyo–Chiba)",
    stations: [
      ["tokyo", 0], ["shin-nihombashi", 1.2], ["bakurocho", 2.3], ["kinshicho", 4.8], ["kameido", 6.3], ["shin-koiwa", 10.0],
      ["koiwa", 12.8], ["ichikawa", 15.4], ["motoyawata", 17.4], ["nishi-funabashi", 19.0], ["funabashi", 23.2], ["tsudanuma", 26.7],
      ["inage", 35.9], ["chiba", 39.2],
    ],
  },
  {
    name: "Tōhoku main (Tokyo–Utsunomiya)",
    stations: [
      ["tokyo", 0], ["kanda", 1.3], ["akihabara", 2.0], ["okachimachi", 3.0], ["ueno", 3.6], ["uguisudani", 4.7], ["nippori", 5.8],
      ["nishi-nippori", 6.3], ["tabata", 7.1], ["oji", 9.9], ["akabane", 13.2], ["kawaguchi", 15.4], ["minami-urawa", 21.7],
      ["urawa", 24.2], ["saitama-shintoshin", 28.5], ["omiya", 30.3], ["kuki", 48.9], ["koga", 64.7], ["oyama", 80.6],
      ["utsunomiya", 109.5],
    ],
  },
  {
    // Saikyō line north of Akabane: fares use the Tōhoku main line km (Akabane–Ōmiya 17.1 km).
    name: "Saikyō line (Akabane–Ōmiya)",
    stations: [["akabane", 0], ["musashi-urawa", 11.0], ["omiya", 17.1]],
  },
  {
    name: "Akabane line (Ikebukuro–Akabane)",
    stations: [["ikebukuro", 0], ["itabashi", 1.8], ["akabane", 5.5]],
  },
  {
    name: "Takasaki line (Ōmiya–Takasaki)",
    stations: [["omiya", 0], ["ageo", 8.2], ["okegawa", 12.6], ["konosu", 18.2], ["kumagaya", 34.4], ["honjo", 50.8], ["takasaki", 74.7]],
  },
  {
    name: "Jōban line (Nippori–Toride)",
    stations: [["nippori", 0], ["kita-senju", 3.4], ["ayase", 5.9], ["kanamachi", 9.9], ["matsudo", 13.5], ["kashiwa", 24.7], ["abiko", 29.1], ["toride", 35.2]],
  },
  {
    name: "Musashino line (Fuchūhommachi–Nishi-Funabashi)",
    stations: [
      ["fuchuhommachi", 0], ["nishi-kokubunji", 3.6], ["shin-akitsu", 12.0], ["musashi-urawa", 29.1], ["minami-urawa", 31.0],
      ["minami-koshigaya", 44.4], ["shin-matsudo", 58.6], ["nishi-funabashi", 71.8],
    ],
  },
  {
    name: "Musashino line, Keiyō branch (Nishi-Funabashi–Minami-Funabashi)",
    stations: [["nishi-funabashi", 0], ["minami-funabashi", 5.4]],
  },
  {
    name: "Keiyō line (Tokyo–Soga)",
    stations: [
      ["tokyo", 0], ["hatchobori", 1.2], ["shiomi", 5.4], ["shin-kiba", 7.4], ["kasai-rinkai-koen", 10.6], ["maihama", 12.7],
      ["shin-urayasu", 16.1], ["minami-funabashi", 22.6], ["kaihimmakuhari", 28.3], ["soga", 43.0],
    ],
  },
  {
    name: "Nambu line (Kawasaki–Tachikawa)",
    stations: [["kawasaki", 0], ["musashi-kosugi", 7.5], ["musashi-mizonokuchi", 12.7], ["noborito", 17.2], ["bubaigawara", 24.6], ["tachikawa", 35.5]],
  },
  {
    name: "Yokohama line (Higashi-Kanagawa–Hachiōji)",
    stations: [
      ["higashi-kanagawa", 0], ["kikuna", 2.9], ["shin-yokohama", 5.5], ["nagatsuta", 16.9], ["machida", 22.9], ["sagamihara", 28.6],
      ["hashimoto", 33.8], ["hachioji", 42.6],
    ],
  },
];

/** A JR East fare band: up to `maxKm` (inclusive, whole km). */
export interface JrFareBand {
  maxKm: number;
  ticket: number;
  ic: number;
  /** 1-month commuter pass (通勤定期), adult. */
  pass1m: number;
}

/** JR East 幹線 fares by operating km (hand-entered estimate, see the file header). */
export const JR_FARE_BANDS: readonly JrFareBand[] = [
  { maxKm: 3, ticket: 160, ic: 155, pass1m: 4820 },
  { maxKm: 6, ticket: 200, ic: 195, pass1m: 5700 },
  { maxKm: 10, ticket: 220, ic: 214, pass1m: 6300 },
  { maxKm: 15, ticket: 260, ic: 253, pass1m: 7700 },
  { maxKm: 20, ticket: 350, ic: 341, pass1m: 9800 },
  { maxKm: 25, ticket: 440, ic: 429, pass1m: 11900 },
  { maxKm: 30, ticket: 540, ic: 528, pass1m: 13800 },
  { maxKm: 35, ticket: 630, ic: 616, pass1m: 15700 },
  { maxKm: 40, ticket: 720, ic: 704, pass1m: 17400 },
  { maxKm: 45, ticket: 820, ic: 803, pass1m: 19100 },
  { maxKm: 50, ticket: 910, ic: 891, pass1m: 20700 },
  { maxKm: 60, ticket: 1050, ic: 1034, pass1m: 23500 },
  { maxKm: 70, ticket: 1250, ic: 1232, pass1m: 26600 },
  { maxKm: 80, ticket: 1430, ic: 1408, pass1m: 29400 },
  { maxKm: 90, ticket: 1610, ic: 1584, pass1m: 32200 },
  { maxKm: 100, ticket: 1800, ic: 1782, pass1m: 35000 },
  { maxKm: 120, ticket: 2100, ic: 2079, pass1m: 39800 },
];

/** 3-month = 1-month × 3 × 0.95 and 6-month = 1-month × 6 × 0.9, rounded down to 10 yen (JR East and the Tokyo subways). */
export function passFromMonthly(oneMonth: number): CommuterPassJson {
  return { oneMonth, threeMonths: floor10(oneMonth * 3 * 0.95), sixMonths: floor10(oneMonth * 6 * 0.9) };
}

type Graph = Map<string, Map<string, number>>;

function buildGraph(chains: readonly KmChain[]): Graph {
  const g: Graph = new Map();
  const link = (a: string, b: string, km: number) => {
    const edges = g.get(a) ?? new Map<string, number>();
    const prev = edges.get(b);
    if (prev === undefined || km < prev) edges.set(b, km);
    g.set(a, edges);
  };
  for (const chain of chains) {
    for (let i = 1; i < chain.stations.length; i++) {
      const [a, ka] = chain.stations[i - 1]!;
      const [b, kb] = chain.stations[i]!;
      const km = Math.round(Math.abs(kb - ka) * 10) / 10;
      link(a, b, km);
      link(b, a, km);
    }
  }
  return g;
}

const GRAPH = buildGraph(JR_KM_CHAINS);

/** Every station in the JR km graph. */
export const JR_STATIONS: ReadonlySet<string> = new Set(GRAPH.keys());

/** Shortest operating km between two JR stations (Dijkstra), null when either is not in the graph. */
export function jrShortestKm(from: string, to: string, graph: Graph = GRAPH): number | null {
  if (!graph.has(from) || !graph.has(to)) return null;
  if (from === to) return 0;
  const dist = new Map<string, number>([[from, 0]]);
  const done = new Set<string>();
  // The graph is ~200 nodes: a linear scan for the minimum is plenty.
  for (;;) {
    let best: string | null = null;
    let bestD = Infinity;
    for (const [node, d] of dist) {
      if (!done.has(node) && d < bestD) {
        best = node;
        bestD = d;
      }
    }
    if (best === null) return null;
    if (best === to) return Math.round(bestD * 10) / 10;
    done.add(best);
    for (const [next, km] of graph.get(best) ?? []) {
      const nd = bestD + km;
      if (nd < (dist.get(next) ?? Infinity)) dist.set(next, nd);
    }
  }
}

/** The band for `km` (rounded up to a whole km, minimum 1), null beyond the table. */
export function jrBand(km: number): JrFareBand | null {
  const whole = Math.max(1, Math.ceil(km - 1e-9));
  return JR_FARE_BANDS.find((b) => whole <= b.maxKm) ?? null;
}

export interface JrFare {
  km: number;
  ticketFare: number;
  icFare: number;
  commuterPass: CommuterPassJson;
}

/** JR East fare between two catalog stations, null when unknown (not in the graph or beyond the table). */
export function jrFare(from: string, to: string): JrFare | null {
  const km = jrShortestKm(from, to);
  if (km === null || km <= 0) return null;
  const band = jrBand(km);
  if (!band) return null;
  return { km, ticketFare: band.ticket, icFare: band.ic, commuterPass: passFromMonthly(band.pass1m) };
}
