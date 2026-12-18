import type { Hono } from "hono";
import { z } from "zod";
import { clientIp } from "../http/auth.js";
import { LINES } from "../types.js";
import { reportSchema, type ReportService } from "./service.js";
// Wave 2 (seats): "seat" / "standing" ride reports feed the seat model (seats/), not the disruption summaries.
import { isSeatReportKind } from "../seats/service.js";
import type { SeatReportHandler } from "../seats/routes.js";

const summaryQuerySchema = z.object({ line: z.enum(LINES).optional() });
const issues = (e: z.ZodError) => e.issues.map((i) => ({ path: i.path.join("."), message: i.message }));

export function registerReportRoutes(app: Hono, service: ReportService, logger: Pick<Console, "error"> = console, seatReports: SeatReportHandler | null = null): void {
  app.post("/v1/reports", async (c) => {
    let body: unknown;
    try {
      body = await c.req.json();
    } catch {
      return c.json({ error: "invalid_json" }, 400);
    }
    // Wave 2 (seats)
    if (seatReports && isSeatReportKind((body as { kind?: unknown } | null)?.kind)) return seatReports(c, body);
    const parsed = reportSchema.safeParse(body);
    if (!parsed.success) return c.json({ error: "invalid_body", issues: issues(parsed.error) }, 400);
    let res;
    try {
      res = await service.submit(parsed.data, clientIp((n) => c.req.header(n)));
    } catch (err) {
      logger.error(`[reports] submit failed: ${(err as Error)?.message ?? err}`);
      return c.json({ error: "reports_unavailable" }, 503);
    }
    if (!res.ok) {
      c.header("Retry-After", String(res.retryAfterSec));
      return c.json({ error: res.error, retryAfterSec: res.retryAfterSec }, res.error === "duplicate" ? 409 : 429);
    }
    const { id, receivedAt, line, kind, station } = res.report;
    return c.json({ id, receivedAt, line, kind, station }, 201);
  });

  app.get("/v1/reports/summary", async (c) => {
    const parsed = summaryQuerySchema.safeParse(c.req.query());
    if (!parsed.success) return c.json({ error: "invalid_query", issues: issues(parsed.error) }, 400);
    const { line } = parsed.data;
    try {
      const summaries = await service.summaries(line ? [line] : LINES);
      c.header("Cache-Control", "public, max-age=15");
      return c.json(line ? summaries[0] : { generatedAt: new Date().toISOString(), lines: summaries });
    } catch (err) {
      logger.error(`[reports] summary failed: ${(err as Error)?.message ?? err}`);
      return c.json({ error: "reports_unavailable" }, 503);
    }
  });
}
