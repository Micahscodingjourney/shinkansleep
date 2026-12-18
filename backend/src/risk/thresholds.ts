import type { LineId } from "../types.js";

/**
 * Per-line operating rules for wind, rain and snow, from public operator practice. Railways in Japan
 * regulate on their own trackside instruments (instantaneous wind speed from anemometers on bridges and
 * embankments; hourly and cumulative rainfall from rain gauges along the line). We only have model
 * forecasts (Open-Meteo 10 m gusts, hourly precipitation and snowfall) at a few points, so these numbers
 * are used as *scales* for the risk model's features (forecast / threshold), not as rules we enforce.
 *
 * Every row says where the number comes from. Values marked "Owner approved" are approximations of published
 * practice that vary by section; the model's coefficients absorb a constant offset, so a slightly wrong
 * threshold shifts the curve rather than breaking it.
 */
export interface LineThresholds {
  /** Instantaneous wind (m/s) at which trains slow down (速度規制). */
  windSlowMs: number;
  /** Instantaneous wind (m/s) at which trains stop (運転中止 / 運転見合わせ). */
  windStopMs: number;
  /** Hourly rainfall (mm/h) at which service is typically regulated or stopped. */
  rainStopMmH: number;
  /** Snowfall rate (cm/h) at which delays become likely. */
  snowTroubleCmH: number;
  /**
   * 0..1: how exposed the line is to wind (long open river bridges, bay shore, elevated track = 1;
   * underground = 0). Multiplies the wind feature.
   */
  exposure: number;
  source: string;
}

/**
 * JR East conventional lines: since the 2005 Uetsu Line derailment (Aircraft and Railway Accidents
 * Investigation Commission report, 2008), JR East slows trains at 20 m/s and stops them at 25 m/s on
 * wind-regulated sections (30 m/s where windbreak fences are installed). Source: JR East's published
 * strong-wind countermeasures (強風対策) and the accident report. Owner approved 2026-12-18 (per-section values may differ).
 */
const JR_EAST_CONVENTIONAL = { windSlowMs: 20, windStopMs: 25 } as const;
/**
 * JR East conventional rain rules are per section (hourly and cumulative rainfall from rain gauges);
 * 40 mm/h is a typical hourly stop value for Kanto sections. Owner approved 2026-12-18.
 */
const JR_EAST_RAIN_MMH = 40;

/**
 * Shinkansen: trains are slowed from 20-25 m/s and stopped at 30 m/s (JR East, JR Central, JR West
 * public explanations of their wind regulation and weather disaster prevention). Tokaido rain regulation uses hourly and cumulative rainfall (and since 2020 a soil
 * water index); 60 mm/h is a conservative hourly proxy. Owner approved 2026-12-18.
 */
const SHINKANSEN_WIND = { windSlowMs: 25, windStopMs: 30 } as const;
const SHINKANSEN_RAIN_MMH = 60;

/** Subways: wind only matters on the few above-ground river crossings; rain stops trains only by flooding. */
const SUBWAY = { windSlowMs: 20, windStopMs: 25, rainStopMmH: 80, snowTroubleCmH: 5 } as const;

/** Private lines between Yokohama and Tokyo: 20 / 25 m/s on their Tama river bridges (operator notices). Owner approved 2026-12-18. */
const PRIVATE = { windSlowMs: 20, windStopMs: 25, rainStopMmH: 50, snowTroubleCmH: 2 } as const;

const kanto = (exposure: number, extra: Partial<LineThresholds> & { source: string }): LineThresholds => ({
  ...JR_EAST_CONVENTIONAL,
  rainStopMmH: JR_EAST_RAIN_MMH,
  // Tokyo-area surface lines struggle from about 1 cm/h of snow (points freezing, overhead wire icing).
  snowTroubleCmH: 1,
  exposure,
  ...extra,
});

export const LINE_THRESHOLDS: Record<LineId, LineThresholds> = {
  // --- Shinkansen -------------------------------------------------------------------------------
  tokaido: { ...SHINKANSEN_WIND, rainStopMmH: SHINKANSEN_RAIN_MMH, snowTroubleCmH: 2, exposure: 0.5, source: "JR Central wind/rain regulation (30 m/s stop; hourly + cumulative rain); Sekigahara snow slows trains from light snowfall" },
  sanyo: { ...SHINKANSEN_WIND, rainStopMmH: SHINKANSEN_RAIN_MMH, snowTroubleCmH: 4, exposure: 0.3, source: "JR West Sanyo Shinkansen wind regulation (30 m/s stop); mostly tunnels" },
  kyushu: { ...SHINKANSEN_WIND, rainStopMmH: SHINKANSEN_RAIN_MMH, snowTroubleCmH: 4, exposure: 0.3, source: "JR Kyushu Shinkansen wind regulation (30 m/s stop); heavy-rain stops in the rainy season" },
  tohoku: { ...SHINKANSEN_WIND, rainStopMmH: SHINKANSEN_RAIN_MMH, snowTroubleCmH: 5, exposure: 0.4, source: "JR East Shinkansen wind regulation (30 m/s stop); snow-proof track (sprinklers, snow sheds)" },
  yamagata: { ...JR_EAST_CONVENTIONAL, rainStopMmH: JR_EAST_RAIN_MMH, snowTroubleCmH: 3, exposure: 0.7, source: "Mini-Shinkansen on conventional track (Ou Line): JR East conventional rules, 20 / 25 m/s; Itaya pass snow and wind" },
  akita: { ...JR_EAST_CONVENTIONAL, rainStopMmH: JR_EAST_RAIN_MMH, snowTroubleCmH: 3, exposure: 0.7, source: "Mini-Shinkansen on conventional track (Tazawako / Ou Lines): JR East conventional rules, 20 / 25 m/s" },
  joetsu: { ...SHINKANSEN_WIND, rainStopMmH: SHINKANSEN_RAIN_MMH, snowTroubleCmH: 6, exposure: 0.3, source: "JR East Shinkansen wind regulation (30 m/s stop); sprinkler snow clearing handles heavy snow" },
  hokuriku: { ...SHINKANSEN_WIND, rainStopMmH: SHINKANSEN_RAIN_MMH, snowTroubleCmH: 5, exposure: 0.4, source: "JR East / JR West Shinkansen wind regulation (30 m/s stop); Chikuma river flooding (2019) shows rain risk" },
  hokkaido: { ...SHINKANSEN_WIND, rainStopMmH: SHINKANSEN_RAIN_MMH, snowTroubleCmH: 5, exposure: 0.5, source: "JR Hokkaido Shinkansen wind regulation (30 m/s stop); Seikan tunnel approaches exposed" },
  nishiKyushu: { ...SHINKANSEN_WIND, rainStopMmH: SHINKANSEN_RAIN_MMH, snowTroubleCmH: 4, exposure: 0.3, source: "JR Kyushu Shinkansen wind regulation (30 m/s stop)" },
  // --- JR East Tokyo area --------------------------------------------------------------------------
  yamanote: kanto(0.1, { source: "JR East conventional rules (20 / 25 m/s); loop line is sheltered, wind stops are rare" }),
  keihinTohoku: kanto(0.3, { source: "JR East conventional rules (20 / 25 m/s); Tama and Arakawa bridges" }),
  saikyo: kanto(0.5, { source: "JR East conventional rules (20 / 25 m/s); long Arakawa bridge (Kita-Akabane - Ukima-Funado)" }),
  shonanShinjuku: kanto(0.4, { source: "JR East conventional rules (20 / 25 m/s); Arakawa and Tama bridges" }),
  uenoTokyo: kanto(0.3, { source: "JR East conventional rules (20 / 25 m/s)" }),
  tokaidoLine: kanto(0.5, { source: "JR East conventional rules (20 / 25 m/s); Tama and Sagami river bridges, coastal west of Odawara" }),
  yokosuka: kanto(0.3, { source: "JR East conventional rules (20 / 25 m/s); mostly cuttings and tunnels south of Ofuna" }),
  chuoRapid: kanto(0.2, { source: "JR East conventional rules (20 / 25 m/s); Tama river bridge (Tachikawa - Hino)" }),
  chuoSobuLocal: kanto(0.4, { source: "JR East conventional rules (20 / 25 m/s); Arakawa / Edogawa bridges" }),
  sobuRapid: kanto(0.6, { source: "JR East conventional rules (20 / 25 m/s); Arakawa / Edogawa bridges, often slowed in winter monsoon" }),
  keiyo: kanto(1, { windSlowMs: 20, windStopMs: 25, source: "JR East: Keiyo Line slows at 20 m/s and stops at 25 m/s; bay-shore viaducts and Arakawa bridge make it the most wind-sensitive Tokyo line" }),
  musashino: kanto(0.8, { source: "JR East conventional rules (20 / 25 m/s); long viaducts and Arakawa / Edogawa bridges, often stopped with the Keiyo Line" }),
  nambu: kanto(0.3, { source: "JR East conventional rules (20 / 25 m/s); Tama river bridge" }),
  yokohamaLine: kanto(0.2, { source: "JR East conventional rules (20 / 25 m/s)" }),
  jobanRapid: kanto(0.5, { source: "JR East conventional rules (20 / 25 m/s); Arakawa, Edogawa and Tone bridges" }),
  jobanLocal: kanto(0.4, { source: "JR East conventional rules (20 / 25 m/s); Edogawa bridge" }),
  utsunomiya: kanto(0.6, { source: "JR East conventional rules (20 / 25 m/s); Arakawa and Tone bridges" }),
  takasaki: kanto(0.5, { source: "JR East conventional rules (20 / 25 m/s); Arakawa bridge" }),
  tokyoMonorail: { windSlowMs: 20, windStopMs: 25, rainStopMmH: 60, snowTroubleCmH: 2, exposure: 0.9, source: "Tokyo Monorail runs elevated along the bay; slows / stops in strong wind like JR East (20 / 25 m/s). Owner approved 2026-12-18" },
  // --- Subways (underground except the crossings named) --------------------------------------------
  metroGinza: { ...SUBWAY, exposure: 0, source: "Tokyo Metro, fully underground (Shibuya terminal is elevated but sheltered)" },
  metroMarunouchi: { ...SUBWAY, exposure: 0.1, source: "Tokyo Metro; short surface sections (Myogadani, Yotsuya, Ochanomizu)" },
  metroHibiya: { ...SUBWAY, exposure: 0.05, source: "Tokyo Metro, nearly all underground" },
  metroTozai: { ...SUBWAY, exposure: 0.8, source: "Tokyo Metro Tozai: Arakawa / Nakagawa bridge (Minami-Sunamachi - Nishi-Kasai) slows at 20 m/s and stops at 25 m/s" },
  metroChiyoda: { ...SUBWAY, exposure: 0.1, source: "Tokyo Metro; Arakawa crossing at Kita-Senju / Ayase on the surface" },
  metroYurakucho: { ...SUBWAY, exposure: 0.05, source: "Tokyo Metro, nearly all underground" },
  metroHanzomon: { ...SUBWAY, exposure: 0, source: "Tokyo Metro, fully underground" },
  metroNamboku: { ...SUBWAY, exposure: 0, source: "Tokyo Metro, fully underground" },
  metroFukutoshin: { ...SUBWAY, exposure: 0.05, source: "Tokyo Metro, nearly all underground" },
  toeiAsakusa: { ...SUBWAY, exposure: 0, source: "Toei, fully underground" },
  toeiMita: { ...SUBWAY, exposure: 0.2, source: "Toei Mita: elevated north of Shimura-Sakaue" },
  toeiShinjuku: { ...SUBWAY, exposure: 0.4, source: "Toei Shinjuku: Arakawa / Edogawa bridges east of Higashi-Ojima" },
  toeiOedo: { ...SUBWAY, exposure: 0, source: "Toei, fully underground" },
  // --- Private lines ---------------------------------------------------------------------------------
  tokyuToyoko: { ...PRIVATE, exposure: 0.3, source: "Tokyu: Tama river bridge (Den-en-chofu - Shin-Maruko). Owner approved 2026-12-18" },
  tokyuMeguro: { ...PRIVATE, exposure: 0.3, source: "Tokyu: Tama river bridge shared with the Toyoko Line. Owner approved 2026-12-18" },
  tokyuDenEnToshi: { ...PRIVATE, exposure: 0.3, source: "Tokyu: Tama river bridge (Futako-Tamagawa). Owner approved 2026-12-18" },
  keikyuMain: { ...PRIVATE, exposure: 0.5, source: "Keikyu: Rokugo Tama river bridge and bay-side viaducts. Owner approved 2026-12-18" },
  minatomirai: { ...SUBWAY, exposure: 0, source: "Minatomirai Line, fully underground" },
  sotetsuMain: { ...PRIVATE, exposure: 0.2, source: "Sotetsu: inland, mostly cuttings. Owner approved 2026-12-18" },
  yokohamaBlue: { ...SUBWAY, exposure: 0.05, source: "Yokohama Municipal Subway, short surface sections" },
};
