import { type FetchLike, USER_AGENT } from "./types.js";

/** GET a JSON document from an operator site. Strips a UTF-8 BOM (JR Hokkaido and JR Central send one). */
export async function fetchJson(fetchImpl: FetchLike, url: string, label: string, signal?: AbortSignal): Promise<unknown> {
  const res = await fetchImpl(url, {
    headers: { "User-Agent": USER_AGENT, Accept: "application/json" },
    signal,
  });
  if (!res.ok) throw new Error(`${label} HTTP ${res.status} for ${url}`);
  const text = (await res.text()).replace(/^﻿/, "");
  return JSON.parse(text) as unknown;
}

/** Today's date in Japan as YYYY-MM-DD. */
export function jstDate(at: Date): string {
  return new Date(at.getTime() + 9 * 3_600_000).toISOString().slice(0, 10);
}
