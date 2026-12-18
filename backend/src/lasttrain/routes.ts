/**
 * Wave 2 (evening): GET /v1/last-train?from=<station>&to=<station>&at=<ISO>.
 * Stations are the app's `StationCatalog` slugs. See docs/API.md.
 */
import type { Hono } from "hono";
import { z } from "zod";
import type { LastTrainService } from "./service.js";

const slug = z.string().regex(/^[a-z0-9]+(-[a-z0-9]+)*$/, "station slug, e.g. akasaka-mitsuke").max(40);
const query = z.object({ from: slug, to: slug, at: z.iso.datetime({ offset: true }).optional() });

/** `at` may be up to 6 h in the past (tonight's service day started earlier) and 7 days ahead. */
export const LAST_TRAIN_PAST_H = 6;
export const LAST_TRAIN_AHEAD_DAYS = 7;

export interface LastTrainRouteDeps {
  service: LastTrainService;
  now: () => Date;
}

export function registerLastTrainRoutes(app: Hono, deps: LastTrainRouteDeps): void {
  app.get("/v1/last-train", async (c) => {
    const parsed = query.safeParse(c.req.query());
    if (!parsed.success) {
      return c.json({ error: "invalid_query", issues: parsed.error.issues.map((i) => ({ path: i.path.join("."), message: i.message })) }, 400);
    }
    const { from, to } = parsed.data;
    if (from === to) return c.json({ error: "invalid_query", issues: [{ path: "to", message: "from and to must differ" }] }, 400);
    const now = deps.now();
    const at = parsed.data.at ? new Date(parsed.data.at) : now;
    if (at.getTime() < now.getTime() - LAST_TRAIN_PAST_H * 3_600_000 || at.getTime() > now.getTime() + LAST_TRAIN_AHEAD_DAYS * 86_400_000) {
      return c.json({ error: "invalid_range", message: `at must be within ${LAST_TRAIN_PAST_H} h ago and ${LAST_TRAIN_AHEAD_DAYS} days ahead` }, 400);
    }
    let result;
    try {
      result = await deps.service.lastTrain(from, to, at);
    } catch {
      result = { ok: false as const, error: "no_timetable" as const };
    }
    if (!result.ok) return c.json({ error: result.error }, 404);
    c.header("Cache-Control", "public, max-age=60");
    return c.json(result.body);
  });
}
