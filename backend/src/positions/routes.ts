import type { Hono } from "hono";
import type { AnomalyService } from "../anomaly/service.js";
import type { PositionService } from "./service.js";
import type { ShinkansenPositionService } from "./shinkansen.js";

export interface PositionRouteDeps {
  positions: Pick<PositionService, "positions" | "supports">;
  anomalies?: Pick<AnomalyService, "latest"> | null;
  /** Tōkaidō/Sanyō Shinkansen positions from JR Central (no anomaly detection on these). */
  shinkansen?: Pick<ShinkansenPositionService, "positions" | "supports"> | null;
}

/**
 * GET /v1/positions/:line and GET /v1/anomalies/:line (docs/WAVE2.md section 2, docs/API.md).
 * Lines without a position feed answer 404 `unsupported_line`. Both cache 30 s.
 */
export function registerPositionRoutes(app: Hono, deps: PositionRouteDeps): void {
  app.get("/v1/positions/:line", async (c) => {
    const line = c.req.param("line");
    const source = deps.shinkansen?.supports(line) ? deps.shinkansen : deps.positions.supports(line) ? deps.positions : null;
    if (!source) return c.json({ error: "unsupported_line" }, 404);
    const res = await source.positions(line);
    if (!res) return c.json({ error: "unsupported_line" }, 404);
    c.header("Cache-Control", "public, max-age=30");
    return c.json(res);
  });

  app.get("/v1/anomalies/:line", (c) => {
    const line = c.req.param("line");
    if (!deps.anomalies || !deps.positions.supports(line)) return c.json({ error: "unsupported_line" }, 404);
    c.header("Cache-Control", "public, max-age=30");
    return c.json(deps.anomalies.latest(line));
  });
}
