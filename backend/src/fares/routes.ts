/**
 * Wave 3 (report): GET /v1/fares?from=<station>&to=<station> (docs/API.md). Stations are `StationCatalog` slugs.
 * 400 invalid_query, 404 unknown_station / no_fare. Never throws to the client.
 */
import type { Hono } from "hono";
import { z } from "zod";
import type { FaresService } from "./service.js";

const slug = z.string().regex(/^[a-z0-9]+(-[a-z0-9]+)*$/, "station slug, e.g. akasaka-mitsuke").max(40);
const query = z.object({ from: slug, to: slug });

export function registerFareRoutes(app: Hono, deps: { fares: Pick<FaresService, "fares"> }): void {
  app.get("/v1/fares", async (c) => {
    const parsed = query.safeParse(c.req.query());
    if (!parsed.success) {
      return c.json({ error: "invalid_query", issues: parsed.error.issues.map((i) => ({ path: i.path.join("."), message: i.message })) }, 400);
    }
    const { from, to } = parsed.data;
    if (from === to) return c.json({ error: "invalid_query", issues: [{ path: "to", message: "from and to must differ" }] }, 400);
    let result;
    try {
      result = await deps.fares.fares(from, to);
    } catch {
      result = { ok: false as const, error: "no_fare" as const };
    }
    if (!result.ok) return c.json({ error: result.error }, 404);
    c.header("Cache-Control", "public, max-age=3600");
    return c.json(result.body);
  });
}
