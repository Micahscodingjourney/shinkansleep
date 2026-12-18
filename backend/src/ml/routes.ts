import type { Hono } from "hono";
import { z } from "zod";
import { bearerMatches } from "../http/auth.js";
import { isLineId, isShinkansenLine, LINES as ALL_LINES, SHINKANSEN_LINES as LINES } from "../types.js";
import type { DelayDistributionService } from "./distributionService.js";
import { MAX_HORIZON_H, type DelayPredictor } from "./predictor.js";
import type { RetrainResult } from "./train.js";
import { commuterForecast, type FoundationRouteDeps, registerFoundationRoutes } from "./foundation/routes.js"; // Wave 2 (forecast)

export interface ForecastRouteDeps {
  predictor: DelayPredictor;
  /** Runs one retrain (POST /v1/admin/retrain). */
  retrain: (opts: { days?: number }) => Promise<RetrainResult>;
  adminToken: string | null;
  /** GET /v1/delay-distribution (all 49 lines). Omitted -> 404. */
  distributions?: DelayDistributionService | null;
  now: () => Date;
  logger?: Pick<Console, "error">;
  /** Wave 2 (forecast): foundation-forecast admin routes and commuter /v1/forecast. Omitted -> 404 as before. */
  foundation?: FoundationRouteDeps | null;
}

const forecastQuery = z.object({
  line: z.enum(LINES),
  departure: z.iso.datetime({ offset: true }),
});
const distributionQuery = z.object({
  line: z.string(),
  at: z.iso.datetime({ offset: true }).optional(),
});
/** `at` may be up to an hour in the past (a train that already left) and 8 days ahead (next week's plan). */
export const DISTRIBUTION_PAST_MIN = 60;
export const DISTRIBUTION_HORIZON_DAYS = 8;
const retrainQuery = z.object({ days: z.coerce.number().int().min(7).max(366).optional() });
const issues = (e: z.ZodError) => e.issues.map((i) => ({ path: i.path.join("."), message: i.message }));

export function registerForecastRoutes(app: Hono, deps: ForecastRouteDeps): void {
  const logger = deps.logger ?? console;

  app.get("/v1/forecast", async (c) => {
    const q = c.req.query();
    // Forecasts are trained on Shinkansen history only; commuter lines get a clear 404.
    if (q.line && isLineId(q.line) && !isShinkansenLine(q.line)) {
      // Wave 2 (forecast): commuter lines answer 200 from the delay distribution when a model or history exists.
      const dep = z.iso.datetime({ offset: true }).safeParse(q.departure);
      if (deps.distributions && dep.success) {
        const t = new Date(dep.data);
        const now = deps.now().getTime();
        if (t.getTime() < now - 10 * 60_000 || t.getTime() > now + MAX_HORIZON_H * 3_600_000) {
          return c.json({ error: "invalid_range", message: `departure must be within the next ${MAX_HORIZON_H} h` }, 400);
        }
        try {
          const fc = await commuterForecast(deps.distributions, deps.foundation?.service ?? null, q.line, t, deps.now());
          if (fc) {
            c.header("Cache-Control", "public, max-age=60");
            return c.json(fc);
          }
        } catch (err) {
          logger.error(`[ml] commuter forecast failed: ${(err as Error)?.stack ?? err}`);
        }
      }
      return c.json({ error: "unsupported_line", supportedLines: LINES }, 404);
    }
    const parsed = forecastQuery.safeParse(q);
    if (!parsed.success) return c.json({ error: "invalid_query", issues: issues(parsed.error) }, 400);
    const dep = new Date(parsed.data.departure);
    const now = deps.now().getTime();
    if (dep.getTime() < now - 10 * 60_000 || dep.getTime() > now + MAX_HORIZON_H * 3_600_000) {
      return c.json({ error: "invalid_range", message: `departure must be within the next ${MAX_HORIZON_H} h` }, 400);
    }
    const fc = await deps.predictor.forecast(parsed.data.line, dep);
    c.header("Cache-Control", "public, max-age=60");
    return c.json(fc);
  });

  if (deps.distributions) {
    const svc = deps.distributions;
    app.get("/v1/delay-distribution", async (c) => {
      const parsed = distributionQuery.safeParse(c.req.query());
      if (!parsed.success) return c.json({ error: "invalid_query", issues: issues(parsed.error) }, 400);
      const line = parsed.data.line;
      if (!isLineId(line)) return c.json({ error: "unsupported_line", supportedLines: ALL_LINES }, 404);
      const now = deps.now().getTime();
      const at = parsed.data.at ? new Date(parsed.data.at) : new Date(now);
      if (at.getTime() < now - DISTRIBUTION_PAST_MIN * 60_000 || at.getTime() > now + DISTRIBUTION_HORIZON_DAYS * 86_400_000) {
        return c.json({ error: "invalid_range", message: `at must be between ${DISTRIBUTION_PAST_MIN} min ago and ${DISTRIBUTION_HORIZON_DAYS} days ahead` }, 400);
      }
      try {
        const d = await svc.get(line, at);
        c.header("Cache-Control", "public, max-age=60");
        return c.json(d);
      } catch (err) {
        logger.error(`[ml] delay distribution failed: ${(err as Error)?.stack ?? err}`);
        return c.json({ error: "distribution_unavailable" }, 503);
      }
    });
  }

  // Wave 2 (forecast)
  if (deps.foundation) registerFoundationRoutes(app, { ...deps.foundation, adminToken: deps.adminToken, now: deps.now, logger });

  let running: Promise<RetrainResult> | null = null;
  const admin = (header: string | undefined) => !!deps.adminToken && bearerMatches(header, deps.adminToken);

  app.post("/v1/admin/retrain", async (c) => {
    if (!deps.adminToken) return c.json({ error: "not_found" }, 404);
    if (!admin(c.req.header("authorization"))) return c.json({ error: "unauthorized" }, 401);
    const q = retrainQuery.safeParse(c.req.query());
    if (!q.success) return c.json({ error: "invalid_query", issues: issues(q.error) }, 400);
    if (running) return c.json({ error: "retrain_in_progress" }, 409);
    try {
      running = deps.retrain({ days: q.data.days });
      const result = await running;
      await deps.predictor.reload();
      return c.json({ ok: true, ...result });
    } catch (err) {
      logger.error(`[ml] retrain failed: ${(err as Error)?.stack ?? err}`);
      return c.json({ error: "retrain_failed", message: (err as Error)?.message ?? String(err) }, 500);
    } finally {
      running = null;
    }
  });

  app.get("/v1/admin/model", async (c) => {
    if (!deps.adminToken) return c.json({ error: "not_found" }, 404);
    if (!admin(c.req.header("authorization"))) return c.json({ error: "unauthorized" }, 401);
    const a = deps.predictor.current();
    const distributions = deps.distributions?.report() ?? null;
    if (!a) return c.json({ serving: "prior", artifact: null, distributions });
    const { w: _w, delta: _d, calibrators: _c, gbdt: _g, featureMeans: _m, ...meta } = a;
    return c.json({ serving: a.shipGate.passed ? "model" : "prior", artifact: meta, distributions });
  });
}
