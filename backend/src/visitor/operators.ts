/**
 * Wave 3 (visitor): who runs each line and where its delay certificate (遅延証明書) or status page is.
 * Mirrors `CertificateOperator` / `DelayCertificates.operators(for:)` in
 * ios/Shinkansleep/Core/DelayCertificates.swift (checked 2026-12-18; see the comments there).
 * test/visitor.test.ts checks every URL here appears in that Swift file.
 */
import type { LineId } from "../types.js";

export type OperatorId =
  | "jrEast" | "jrCentral" | "jrWest" | "jrKyushu" | "jrHokkaido"
  | "tokyoMetro" | "toei" | "tokyu" | "keikyu" | "sotetsu" | "minatomirai" | "yokohamaMunicipal" | "tokyoMonorail";

export interface OperatorInfo {
  name: string;
  /** Japanese page (always). */
  url: string;
  /** English page when the operator has one. */
  urlEn: string | null;
  /** "certificate": a web delay certificate; "status": a status page (get the certificate at the station). */
  kind: "certificate" | "status";
}

export const OPERATORS: Readonly<Record<OperatorId, OperatorInfo>> = {
  jrEast: { name: "JR East", url: "https://traininfo.jreast.co.jp/delay_certificate/", urlEn: "https://traininfo.jreast.co.jp/delay_certificate/e/", kind: "certificate" },
  jrCentral: { name: "JR Central", url: "https://traininfo.jr-central.co.jp/shinkansen/sp/ja/index.html", urlEn: "https://traininfo.jr-central.co.jp/shinkansen/sp/en/index.html", kind: "status" },
  jrWest: { name: "JR West", url: "https://delay.trafficinfo.westjr.co.jp/", urlEn: null, kind: "certificate" },
  jrKyushu: { name: "JR Kyushu", url: "https://www.jrkyushu.co.jp/trains/info/", urlEn: null, kind: "status" },
  jrHokkaido: { name: "JR Hokkaido", url: "https://www3.jrhokkaido.co.jp/webunkou/", urlEn: null, kind: "status" },
  tokyoMetro: { name: "Tokyo Metro", url: "https://www.tokyometro.jp/unkou/", urlEn: null, kind: "status" },
  toei: { name: "Toei Subway", url: "https://www.kotsu.metro.tokyo.jp/subway/", urlEn: null, kind: "status" },
  tokyu: { name: "Tokyu", url: "https://www.tokyu.co.jp/railway/delay/", urlEn: null, kind: "certificate" },
  keikyu: { name: "Keikyu", url: "https://delay.keikyu.co.jp/delay/", urlEn: null, kind: "certificate" },
  sotetsu: { name: "Sotetsu", url: "https://www.sotetsu.co.jp/train/status/certificate/", urlEn: null, kind: "certificate" },
  minatomirai: { name: "Yokohama Minatomirai Railway", url: "https://www.mm21railway.co.jp/service/delay/", urlEn: null, kind: "certificate" },
  yokohamaMunicipal: { name: "Yokohama Municipal Subway", url: "https://www.city.yokohama.lg.jp/kotsu/", urlEn: null, kind: "status" },
  tokyoMonorail: { name: "Tokyo Monorail", url: "https://www.tokyo-monorail.co.jp/", urlEn: null, kind: "status" },
};

/** Operators of a line, the one most riders deal with first (two for the Hokuriku Shinkansen). */
export function operatorsOf(line: LineId): OperatorId[] {
  switch (line) {
    case "tokaido": return ["jrCentral"];
    case "sanyo": return ["jrWest"];
    case "kyushu": case "nishiKyushu": return ["jrKyushu"];
    case "hokkaido": return ["jrHokkaido"];
    case "hokuriku": return ["jrEast", "jrWest"];
    case "tokyoMonorail": return ["tokyoMonorail"];
    case "metroGinza": case "metroMarunouchi": case "metroHibiya": case "metroTozai": case "metroChiyoda":
    case "metroYurakucho": case "metroHanzomon": case "metroNamboku": case "metroFukutoshin":
      return ["tokyoMetro"];
    case "toeiAsakusa": case "toeiMita": case "toeiShinjuku": case "toeiOedo": return ["toei"];
    case "tokyuToyoko": case "tokyuMeguro": case "tokyuDenEnToshi": return ["tokyu"];
    case "keikyuMain": return ["keikyu"];
    case "minatomirai": return ["minatomirai"];
    case "sotetsuMain": return ["sotetsu"];
    case "yokohamaBlue": return ["yokohamaMunicipal"];
    default: return ["jrEast"]; // Tōhoku, Yamagata, Akita, Jōetsu Shinkansen and the JR East Tokyo-area lines
  }
}
