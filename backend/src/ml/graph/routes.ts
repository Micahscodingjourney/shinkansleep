import type { Context, Hono } from "hono";
import { z } from "zod";
import { bearerMatches } from "../../http/auth.js";
import { isLineId } from "../../types.js";
import { DAY_MS } from "../time.js";
import { type GraphHistory, POSITIONS_EXPORT_MAX_DAYS, positionsCsv } from "./history.js";
import { GRAPH_UPLOAD_PATH, type PropagationService } from "./service.js";

export interface GraphRouteDeps {
  service: PropagationService;
  history: GraphHistory | null;
  adminToken: string | null;
  now: () => Date;
  logger?: Pick<Console, "error">;
}

const isoInstant = z.union([z.iso.datetime({ offset: true }), z.iso.date()]);
const positionsQuery = z.object({
  days: z.coerce.number().int().min(1).max(POSITIONS_EXPORT_MAX_DAYS).optional(),
  to: isoInstant.optional(),
});

/**
 * GET /v1/propagation?line=<id> (public), and the admin routes of the graph-training pipeline
 * (`ADMIN_TOKEN`; 404 when unset, 401 on a wrong token): the positions sibling of the history export and the
 * weights upload. docs/API.md.
 */
export function registerGraphRoutes(app: Hono, deps: GraphRouteDeps): void {
  const logger = deps.logger ?? console;
  const guard = (c: Context): Response | null => {
    if (!deps.adminToken) return c.json({ error: "not_found" }, 404);
    if (!bearerMatches(c.req.header("authorization"), deps.adminToken)) {
      c.header("WWW-Authenticate", 'Bearer realm="shinkansleep"');
      return c.json({ error: "unauthorized" }, 401);
    }
    return null;
  };

  app.get("/v1/propagation", async (c) => {
    const line = c.req.query("line");
    if (!line) return c.json({ error: "invalid_query", issues: [{ path: "line", message: "required" }] }, 400);
    if (!isLineId(line)) return c.json({ error: "unsupported_line" }, 404);
    try {
      const body = await deps.service.get(line);
      c.header("Cache-Control", "public, max-age=60");
      return c.json(body);
    } catch (err) {
      logger.error(`[graph] propagation failed: ${(err as Error)?.stack ?? err}`);
      return c.json({ error: "unavailable" }, 503);
    }
  });

  app.get("/v1/admin/history-export/positions", async (c) => {
    const g = guard(c);
    if (g) return g;
    const q = positionsQuery.safeParse(c.req.query());
    if (!q.success) return c.json({ error: "invalid_query", issues: q.error.issues.map((i) => ({ path: i.path.join("."), message: i.message })) }, 400);
    const to = q.data.to ? new Date(q.data.to) : deps.now();
    const from = new Date(to.getTime() - (q.data.days ?? 7) * DAY_MS);
    const csv = deps.history ? await positionsCsv(deps.history, from, to) : "line,t,station,maxDelayMin,trains\n";
    return new Response(csv, { status: 200, headers: { "Content-Type": "text/csv; charset=utf-8", "Cache-Control": "no-store" } });
  });

  app.post(GRAPH_UPLOAD_PATH, async (c) => {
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
      return c.json({ ok: true, ...r.summary });
    } catch (err) {
      logger.error(`[graph] weights ingest failed: ${(err as Error)?.stack ?? err}`);
      return c.json({ error: "ingest_failed" }, 500);
    }
  });

  app.get(GRAPH_UPLOAD_PATH, (c) => {
    const g = guard(c);
    if (g) return g;
    return c.json({ model: deps.service.summary() });
  });
}
