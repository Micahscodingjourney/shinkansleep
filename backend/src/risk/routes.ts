import type { Hono } from "hono";
import { z } from "zod";
import { bearerMatches } from "../http/auth.js";
import { isLineId, LINES } from "../types.js";
import type { RiskService } from "./service.js";

export interface RiskRouteDeps {
  risk: RiskService;
  now: () => Date;
  /** GET /v1/admin/risk (model + conformal report). Null: 404. */
  adminToken?: string | null;
  logger?: Pick<Console, "error">;
}

/** `at` may be up to an hour ago and three days ahead (the forecast horizon). */
export const RISK_PAST_MIN = 60;
export const RISK_HORIZON_H = 72;

const query = z.object({ at: z.iso.datetime({ offset: true }).optional() });

export function registerRiskRoutes(app: Hono, deps: RiskRouteDeps): void {
  const logger = deps.logger ?? console;

  app.get("/v1/risk/:line", async (c) => {
    const line = c.req.param("line");
    if (!isLineId(line)) return c.json({ error: "unsupported_line", supportedLines: LINES }, 404);
    const parsed = query.safeParse(c.req.query());
    if (!parsed.success) return c.json({ error: "invalid_query", issues: parsed.error.issues.map((i) => ({ path: i.path.join("."), message: i.message })) }, 400);
    const now = deps.now().getTime();
    const at = parsed.data.at ? new Date(parsed.data.at) : new Date(now);
    if (at.getTime() < now - RISK_PAST_MIN * 60_000 || at.getTime() > now + RISK_HORIZON_H * 3_600_000) {
      return c.json({ error: "invalid_range", message: `at must be between ${RISK_PAST_MIN} min ago and ${RISK_HORIZON_H} h ahead` }, 400);
    }
    try {
      const r = await deps.risk.get(line, at);
      c.header("Cache-Control", "public, max-age=300");
      return c.json(r);
    } catch (err) {
      logger.error(`[risk] failed: ${(err as Error)?.stack ?? err}`);
      return c.json({ error: "risk_unavailable" }, 503);
    }
  });

  app.get("/v1/admin/risk", (c) => {
    if (!deps.adminToken) return c.json({ error: "not_found" }, 404);
    if (!bearerMatches(c.req.header("authorization"), deps.adminToken)) return c.json({ error: "unauthorized" }, 401);
    return c.json(deps.risk.report());
  });
}
