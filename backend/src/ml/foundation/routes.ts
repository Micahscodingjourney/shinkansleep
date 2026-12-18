import type { Context, Hono } from "hono";
import { z } from "zod";
import { bearerMatches } from "../../http/auth.js";
import { isLineId, isShinkansenLine, LINES, type LineId } from "../../types.js";
import { probAtLeast } from "../distribution.js";
import type { DelayDistributionService } from "../distributionService.js";
import type { EmpiricalPrior } from "../empirical.js";
import { DAY_MS, MIN_MS } from "../time.js";
import type { DelayForecast, ThresholdForecast } from "../types.js";
import { EXPORT_DEFAULT_DAYS, EXPORT_MAX_DAYS, historyCsv } from "./export.js";
import type { FoundationForecastService } from "./service.js";
import { FOUNDATION_UPLOAD_PATH } from "./types.js";
import type { HistoryReader } from "../types.js";

export interface FoundationRouteDeps {
  service: FoundationForecastService;
  history: Pick<HistoryReader, "iterate">;
}

const isoInstant = z.union([z.iso.datetime({ offset: true }), z.iso.date()]);
const exportQuery = z.object({
  days: z.coerce.number().int().min(1).max(EXPORT_MAX_DAYS).optional(),
  to: isoInstant.optional(),
  /** Comma list of line ids, or "commuter" / "all" (default). */
  lines: z.string().regex(/^[A-Za-z,]+$/).optional(),
});
const issues = (e: z.ZodError) => e.issues.map((i) => ({ path: i.path.join("."), message: i.message }));

function unauthorized(c: Context) {
  c.header("WWW-Authenticate", 'Bearer realm="shinkansleep"');
  return c.json({ error: "unauthorized" }, 401);
}

/**
 * Admin routes of the foundation-forecast pipeline (docs/API.md). Both need `ADMIN_TOKEN` (404 when unset,
 * 401 on a wrong token), checked before any body is read.
 */
export function registerFoundationRoutes(app: Hono, deps: FoundationRouteDeps & { adminToken: string | null; now: () => Date; logger?: Pick<Console, "error"> }): void {
  const logger = deps.logger ?? console;
  const guard = (c: Context): Response | null => {
    if (!deps.adminToken) return c.json({ error: "not_found" }, 404);
    if (!bearerMatches(c.req.header("authorization"), deps.adminToken)) return unauthorized(c);
    return null;
  };

  app.get("/v1/admin/history-export", async (c) => {
    const g = guard(c);
    if (g) return g;
    const q = exportQuery.safeParse(c.req.query());
    if (!q.success) return c.json({ error: "invalid_query", issues: issues(q.error) }, 400);
    const to = q.data.to ? new Date(q.data.to) : deps.now();
    const from = new Date(to.getTime() - (q.data.days ?? EXPORT_DEFAULT_DAYS) * DAY_MS);
    let lines: Set<LineId> | undefined;
    const spec = q.data.lines;
    if (spec === "commuter") lines = new Set(LINES.filter((l) => !isShinkansenLine(l)));
    else if (spec && spec !== "all") {
      const ids = spec.split(",").filter(Boolean);
      const bad = ids.filter((l) => !isLineId(l));
      if (bad.length) return c.json({ error: "invalid_query", issues: [{ path: "lines", message: `unknown line ids: ${bad.join(",")}` }] }, 400);
      lines = new Set(ids as LineId[]);
    }
    const enc = new TextEncoder();
    const it = historyCsv(deps.history, from, to, lines);
    const body = new ReadableStream<Uint8Array>({
      async pull(ctrl) {
        try {
          const next = await it.next();
          if (next.done) ctrl.close();
          else ctrl.enqueue(enc.encode(next.value));
        } catch (err) {
          logger.error(`[ml] history export failed: ${(err as Error)?.message ?? err}`);
          ctrl.error(err);
        }
      },
      async cancel() {
        await it.return(undefined);
      },
    });
    return new Response(body, {
      status: 200,
      headers: {
        "Content-Type": "text/csv; charset=utf-8",
        "Cache-Control": "no-store",
        "Content-Disposition": `attachment; filename="shinkansleep-bins-${from.toISOString().slice(0, 10)}_${to.toISOString().slice(0, 10)}.csv"`,
      },
    });
  });

  app.post(FOUNDATION_UPLOAD_PATH, async (c) => {
    const g = guard(c);
    if (g) return g;
    let body: unknown;
    try {
      body = JSON.parse(await c.req.text());
    } catch {
      return c.json({ error: "invalid_json" }, 400);
    }
    try {
      const r = await deps.service.ingest(body);
      if (!r.ok) return c.json({ error: r.error, ...(r.issues ? { issues: r.issues } : {}) }, r.status);
      return c.json({ ok: true, ...r.set });
    } catch (err) {
      logger.error(`[ml] foundation ingest failed: ${(err as Error)?.stack ?? err}`);
      return c.json({ error: "ingest_failed" }, 500);
    }
  });

  app.get(FOUNDATION_UPLOAD_PATH, (c) => {
    const g = guard(c);
    if (g) return g;
    return c.json({ set: deps.service.summary() });
  });
}

/** Windows of history the empirical prior holds for a line (0: the line's prior is pure network shrinkage). */
export function lineWindows(prior: EmpiricalPrior, line: LineId): number {
  let n = 0;
  for (const [key, c] of Object.entries(prior.counts?.cells ?? {})) {
    if (!key.startsWith(`${line}|`)) continue;
    for (const v of Object.values(c)) n += v;
  }
  return n;
}

/** Wilson score interval for a proportion with effective sample size n. */
function wilson(p: number, n: number, z = 1.645): [number, number] {
  if (n <= 0) return [0, 1];
  const d = 1 + (z * z) / n;
  const c = (p + (z * z) / (2 * n)) / d;
  const h = (z * Math.sqrt((p * (1 - p)) / n + (z * z) / (4 * n * n))) / d;
  return [Math.max(0, c - h), Math.min(1, c + h)];
}

const r2 = (v: number) => Math.round(v * 100) / 100;

/** `/v1/forecast` body for a commuter line (same shape as the Shinkansen one; `line` is any commuter id). */
export type CommuterForecast = Omit<DelayForecast, "line"> & { line: LineId };

/**
 * `/v1/forecast` for a commuter line, derived from the served `/v1/delay-distribution` (foundation model where it
 * passed the gate, else the empirical prior; ACI-recalibrated; live-conditioned near now). Null (-> 404) when
 * there is neither a foundation forecast covering `departure` nor any history for the line.
 * Commuter operators report delays from about 15 min, so P(>= 10) is `observable: false`.
 */
export async function commuterForecast(
  distributions: DelayDistributionService,
  foundation: FoundationForecastService | null,
  line: LineId,
  departure: Date,
  now: Date,
): Promise<CommuterForecast | null> {
  const prior = distributions.empiricalPrior();
  const hasModel = !!foundation?.covers(line, departure);
  const windows = lineWindows(prior, line);
  if (!hasModel && windows === 0) return null;
  const d = await distributions.get(line, departure);
  const model = d.modelVersion.startsWith("foundation-");
  const set = foundation?.current();
  const n = model ? (set?.gate.lines[line]?.n ?? 0) : prior.cellWindows(line, departure) + 20;
  let prev = 1;
  const thresholds: ThresholdForecast[] = ([10, 15, 30] as const).map((m) => {
    const p = Math.min(prev, r2(probAtLeast(d.probabilities, m)));
    prev = p;
    const [lo, hi] = wilson(p, n);
    return { minutes: m, p, interval: [r2(lo), r2(hi)], observable: m !== 10 };
  });
  return {
    line,
    departureAt: departure.toISOString(),
    generatedAt: now.toISOString(),
    horizonMinutes: Math.max(0, Math.round((departure.getTime() - now.getTime()) / MIN_MS)),
    thresholds,
    drivers: [],
    source: model ? "model" : "prior",
    modelVersion: d.modelVersion,
    trainedThrough: model ? (set?.forecast.issuedAt ?? null) : (prior.counts?.to ?? null),
  };
}
