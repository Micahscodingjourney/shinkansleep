import type { Context, Hono } from "hono";
import type { z } from "zod";
import { clientIp, withTimeout } from "../http/auth.js";
import { seatQuerySchema, seatReportSchema, type SeatService } from "./service.js";

const issues = (e: z.ZodError) => e.issues.map((i) => ({ path: i.path.join("."), message: i.message }));

/** GET /v1/seats?line=&from=&to=&at= (docs/API.md). Never slower than 8 s; errors → 503, never a crash. */
export function registerSeatRoutes(app: Hono, service: SeatService, logger: Pick<Console, "error"> = console): void {
  app.get("/v1/seats", async (c) => {
    const parsed = seatQuerySchema.safeParse(c.req.query());
    if (!parsed.success) return c.json({ error: "invalid_query", issues: issues(parsed.error) }, 400);
    let res;
    try {
      res = await withTimeout(service.seats(parsed.data), 8_000);
    } catch (err) {
      logger.error(`[seats] failed: ${(err as Error)?.message ?? err}`);
      c.header("Retry-After", "60");
      return c.json({ error: "seats_unavailable" }, 503);
    }
    if (!res.ok) return c.json({ error: res.error }, res.status);
    c.header("Cache-Control", "public, max-age=300");
    return c.json(res.body);
  });
}

/**
 * The "seat" / "standing" branch of POST /v1/reports (called from reports/routes.ts with the parsed
 * JSON body). Same status codes as the other report kinds: 201, 400, 409 duplicate, 429, 503.
 */
export type SeatReportHandler = (c: Context, body: unknown) => Promise<Response>;

export function seatReportHandler(service: SeatService, logger: Pick<Console, "error"> = console): SeatReportHandler {
  return async (c, body) => {
    const parsed = seatReportSchema.safeParse(body);
    if (!parsed.success) return c.json({ error: "invalid_body", issues: issues(parsed.error) }, 400);
    let res;
    try {
      res = await service.report(parsed.data, clientIp((n) => c.req.header(n)));
    } catch (err) {
      logger.error(`[seats] report failed: ${(err as Error)?.message ?? err}`);
      return c.json({ error: "reports_unavailable" }, 503);
    }
    if (!res.ok) {
      c.header("Retry-After", String(res.retryAfterSec));
      return c.json({ error: res.error, retryAfterSec: res.retryAfterSec }, res.error === "duplicate" ? 409 : 429);
    }
    return c.json(res.report, 201);
  };
}
