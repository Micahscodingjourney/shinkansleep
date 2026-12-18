/**
 * Wave 3 (visitor): GET /v1/visitor/pack?lines=<id,id,...>. See docs/API.md.
 * 200 the pack (all 49 lines when `lines` is missing or empty); 304 when If-None-Match matches;
 * 400 {"error":"unknown_line","line":"..."} for an id the server doesn't know.
 */
import type { Hono } from "hono";
import { buildPack, packETag, parseLines } from "./pack.js";

export interface VisitorRouteDeps {
  now: () => Date;
}

export function registerVisitorRoutes(app: Hono, deps: VisitorRouteDeps): void {
  app.get("/v1/visitor/pack", (c) => {
    const parsed = parseLines(c.req.query("lines"));
    if (!parsed.ok) return c.json({ error: "unknown_line", line: parsed.line }, 400);
    const pack = buildPack(parsed.lines, deps.now());
    const etag = packETag(pack);
    c.header("ETag", etag);
    // Static data: a day in shared caches is fine; the app checks `catalogVersion` anyway.
    c.header("Cache-Control", "public, max-age=86400");
    if (c.req.header("If-None-Match") === etag) return c.body(null, 304);
    return c.json(pack);
  });
}
