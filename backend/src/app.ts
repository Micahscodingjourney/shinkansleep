import { Hono } from "hono";
import { cors } from "hono/cors";
import { z } from "zod";
import type { Snapshot, StatusAggregator } from "./aggregator.js";
import { type HistoryRouteDeps, registerHistoryRoutes } from "./history/routes.js";
import { withTimeout } from "./http/auth.js";
import { type AiRouteDeps, registerAiRoutes } from "./ai/routes.js";
import { type ForecastRouteDeps, registerForecastRoutes } from "./ml/routes.js";
import { registerReportRoutes } from "./reports/routes.js";
import type { ReportService } from "./reports/service.js";
import type { ReportSummary } from "./reports/summary.js";
import type { DeviceStore } from "./store/devices.js";
import { privacyPage, supportPage } from "./pages.js";
import { isLineId, type LineStatus, LINES } from "./types.js";

export const registerSchema = z.object({
  apnsToken: z.string().regex(/^[0-9a-fA-F]{32,200}$/, "apnsToken must be a hex string"),
  plans: z
    .array(
      z.object({
        planId: z.string().min(1).max(100),
        line: z.enum(LINES),
        normalWakeAt: z.iso.datetime({ offset: true }),
      }),
    )
    .max(50),
});

export interface AppDeps {
  aggregator: Pick<StatusAggregator, "getAll" | "get">;
  store: DeviceStore;
  now?: () => Date;
  /** Contact address shown on /privacy and /support. */
  supportEmail?: string | null;
  /** Delay history endpoints (/v1/history/*, /v1/cron/tick). Omitted → those routes 404. */
  history?: Omit<HistoryRouteDeps, "now"> | null;
  /** Crowd reports (/v1/reports*), and the additive `crowd` field on /v1/status. Omitted → 404 / no field. */
  reports?: ReportService | null;
  /** Delay forecasts (/v1/forecast) and model admin (/v1/admin/*). Omitted → 404. */
  forecast?: Omit<ForecastRouteDeps, "now"> | null;
  /** Disruption analyst (/v1/disruptions/:line) and crowd fusion (/v1/crowd/:line). Omitted → 404. */
  ai?: AiRouteDeps | null;
}

/** Additive, informational field on LineStatus; only present when the line has recent reports. */
export type CrowdField = Pick<ReportSummary, "total" | "counts" | "evidence" | "level" | "lastReportAt">;

/** Never lets crowd data slow down or break /v1/status: 1.5 s budget, errors → no field. */
async function withCrowd<T extends LineStatus>(lines: T[], reports: ReportService | null | undefined): Promise<(T & { crowd?: CrowdField })[]> {
  if (!reports) return lines;
  let summaries: ReportSummary[];
  try {
    summaries = await withTimeout(reports.summaries(lines.length === 1 ? [lines[0]!.line] : LINES), 1_500);
  } catch {
    return lines;
  }
  return lines.map((l) => {
    const s = summaries.find((x) => x.line === l.line);
    if (!s || s.total === 0) return l;
    const crowd: CrowdField = { total: s.total, counts: s.counts, evidence: s.evidence, level: s.level, lastReportAt: s.lastReportAt };
    return { ...l, crowd };
  });
}

export function createApp({ aggregator, store, now = () => new Date(), supportEmail = null, history = null, reports = null, forecast = null, ai = null }: AppDeps) {
  const app = new Hono();
  app.use("*", cors());

  app.get("/healthz", (c) => c.json({ ok: true }));

  app.get("/privacy", (c) => c.html(privacyPage(supportEmail)));
  app.get("/support", (c) => c.html(supportPage(supportEmail)));

  app.get("/v1/status", async (c) => {
    const snap: Snapshot = await aggregator.getAll();
    c.header("Cache-Control", "public, max-age=30");
    // Copy, never mutate the aggregator's cached snapshot.
    return c.json(reports ? { ...snap, lines: await withCrowd(snap.lines, reports) } : snap);
  });

  app.get("/v1/status/:line", async (c) => {
    const line = c.req.param("line");
    if (!isLineId(line)) return c.json({ error: "unknown_line", validLines: LINES }, 404);
    c.header("Cache-Control", "public, max-age=30");
    const status = await aggregator.get(line);
    return c.json(reports ? (await withCrowd([status], reports))[0] : status);
  });

  app.post("/v1/devices", async (c) => {
    let body: unknown;
    try {
      body = await c.req.json();
    } catch {
      return c.json({ error: "invalid_json" }, 400);
    }
    const parsed = registerSchema.safeParse(body);
    if (!parsed.success) {
      return c.json({ error: "invalid_body", issues: parsed.error.issues.map((i) => ({ path: i.path.join("."), message: i.message })) }, 400);
    }
    const { apnsToken, plans } = parsed.data;
    const token = apnsToken.toLowerCase();
    if (plans.length === 0) await store.remove(token);
    else await store.upsert({ apnsToken: token, plans, updatedAt: now().toISOString() });
    return c.body(null, 204);
  });

  if (history) registerHistoryRoutes(app, { ...history, now });
  if (reports) registerReportRoutes(app, reports);
  if (forecast) registerForecastRoutes(app, { ...forecast, now });
  if (ai) registerAiRoutes(app, ai);

  app.notFound((c) => c.json({ error: "not_found" }, 404));
  app.onError((err, c) => {
    console.error("[app] unhandled", err);
    return c.json({ error: "internal" }, 500);
  });
  return app;
}
