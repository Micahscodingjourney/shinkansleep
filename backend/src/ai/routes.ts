import type { Hono } from "hono";
import { clientIp } from "../http/auth.js";
import { TokenBucketLimiter } from "../reports/rateLimit.js";
import { isLineId as isAnyLine, isShinkansenLine, LINES as ALL_LINES, SHINKANSEN_LINES } from "../types.js";

/** 404 bodies. The analyst covers all 49 lines; crowd fusion still covers the Shinkansen only. */
const unknownLine = () => ({ error: "unknown_line", validLines: ALL_LINES });
const badCrowdLine = (line: string) =>
  isAnyLine(line) ? { error: "unsupported_line", supportedLines: SHINKANSEN_LINES } : { error: "unknown_line", validLines: SHINKANSEN_LINES };
import type { CrowdService, DisruptionService } from "./service.js";

export interface AiRouteDeps {
  disruptions?: DisruptionService | null;
  crowd?: CrowdService | null;
  logger?: Pick<Console, "error">;
  /** Per-IP limiter for the AI endpoints (default burst 30, 1 per 2 s). */
  limiter?: TokenBucketLimiter;
}

export function registerAiRoutes(app: Hono, deps: AiRouteDeps): void {
  const logger = deps.logger ?? console;
  const limiter = deps.limiter ?? new TokenBucketLimiter(30, 0.5);
  const limited = (ip: string) => limiter.take(`ai:${ip}`);

  if (deps.disruptions) {
    const svc = deps.disruptions;
    app.get("/v1/disruptions/:line", async (c) => {
      const line = c.req.param("line");
      if (!isAnyLine(line)) return c.json(unknownLine(), 404);
      const wait = limited(clientIp((n) => c.req.header(n)));
      if (wait) {
        c.header("Retry-After", String(wait));
        return c.json({ error: "rate_limited", retryAfterSec: wait }, 429);
      }
      try {
        const a = await svc.get(line);
        c.header("Cache-Control", "public, max-age=30");
        if (!a) return c.body(null, 204);
        return c.json(a);
      } catch (err) {
        logger.error(`[ai] disruption analysis failed: ${(err as Error)?.message ?? err}`);
        return c.json({ error: "analysis_unavailable" }, 503);
      }
    });
  }

  if (deps.crowd) {
    const svc = deps.crowd;
    app.get("/v1/crowd/:line", async (c) => {
      const line = c.req.param("line");
      if (!isShinkansenLine(line)) return c.json(badCrowdLine(line), 404);
      try {
        c.header("Cache-Control", "public, max-age=15");
        return c.json(await svc.belief(line));
      } catch (err) {
        logger.error(`[ai] crowd belief failed: ${(err as Error)?.message ?? err}`);
        return c.json({ error: "crowd_unavailable" }, 503);
      }
    });
  }
}
