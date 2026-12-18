import { Hono } from "hono";
import { bodyLimit } from "hono/body-limit";
import { cors } from "hono/cors";
import { secureHeaders } from "hono/secure-headers";
import { z } from "zod";
import type { Snapshot, StatusAggregator } from "./aggregator.js";
import { type HistoryRouteDeps, registerHistoryRoutes } from "./history/routes.js";
import { clientIp, withTimeout } from "./http/auth.js";
import { TokenBucketLimiter } from "./reports/rateLimit.js";
import { type AiRouteDeps, registerAiRoutes } from "./ai/routes.js";
import { type ForecastRouteDeps, registerForecastRoutes } from "./ml/routes.js";
import { FOUNDATION_MAX_BODY_BYTES, FOUNDATION_UPLOAD_PATH } from "./ml/foundation/types.js"; // Wave 2 (forecast)
import { registerReportRoutes } from "./reports/routes.js";
import { registerLastTrainRoutes } from "./lasttrain/routes.js"; // Wave 2 (evening)
import type { LastTrainService } from "./lasttrain/service.js"; // Wave 2 (evening)
import { registerVisitorRoutes } from "./visitor/routes.js"; // Wave 3 (visitor)
import type { ReportService } from "./reports/service.js";
import type { ReportSummary } from "./reports/summary.js";
import type { DeviceStore } from "./store/devices.js";
// Wave 2 (seats)
import { registerSeatRoutes, seatReportHandler } from "./seats/routes.js";
import type { SeatService } from "./seats/service.js";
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
  // Wave 2 (seats): sleep-seat odds (/v1/seats) and "seat"/"standing" reports. Omitted → 404 / kind rejected.
  seats?: SeatService | null;
  // Wave 2 (evening): last train tonight (/v1/last-train). Omitted → 404.
  lastTrain?: LastTrainService | null;
  /** Abuse limits. Defaults suit one small Render instance; tests can loosen them. */
  limits?: Partial<AppLimits>;
}

export interface AppLimits {
  /** Largest request body accepted, in bytes. Every client payload is well under 16 KB. */
  maxBodyBytes: number;
  /** Per-IP budget for all /v1 requests (burst, then refill per second). */
  apiLimiter: TokenBucketLimiter;
  /** Per-IP budget for POST /v1/devices, which writes to the device store. */
  deviceLimiter: TokenBucketLimiter;
  /** Most push registrations kept in memory; new tokens past this get 503. */
  maxDevices: number;
}

export const defaultLimits = (): AppLimits => ({
  maxBodyBytes: 64 * 1024,
  // A phone refreshes a handful of endpoints every few minutes; 120 burst, 2/s sustained is plenty.
  apiLimiter: new TokenBucketLimiter(120, 2),
  // Registrations happen when plans change: burst 20, then one per 30 s.
  deviceLimiter: new TokenBucketLimiter(20, 1 / 30),
  maxDevices: 100_000,
});

function tooMany(c: import("hono").Context, wait: number) {
  c.header("Retry-After", String(wait));
  return c.json({ error: "rate_limited", retryAfterSec: wait }, 429);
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

export function createApp({ aggregator, store, now = () => new Date(), supportEmail = null, history = null, reports = null, forecast = null, ai = null, seats = null, lastTrain = null, limits }: AppDeps) {
  const lim: AppLimits = { ...defaultLimits(), ...limits };
  const app = new Hono();
  // Standard hardening headers (nosniff, frame deny, HSTS, no referrer leaks...). The HTML pages are
  // static and inline-styled only, so a strict CSP fits them.
  app.use(
    "*",
    secureHeaders({
      contentSecurityPolicy: { defaultSrc: ["'none'"], styleSrc: ["'unsafe-inline'"], imgSrc: ["'self'", "data:"], frameAncestors: ["'none'"], baseUri: ["'none'"], formAction: ["'none'"] },
      strictTransportSecurity: "max-age=31536000; includeSubDomains",
    }),
  );
  // The iOS app does not need CORS; browsers may only read public data, never write or use admin routes.
  app.use("/v1/*", cors({ origin: "*", allowMethods: ["GET", "HEAD"], credentials: false }));
  // Wave 2 (forecast): the admin foundation-forecast upload (token checked before its body is read) may be up to 2 MB.
  const uploadLimit = bodyLimit({ maxSize: FOUNDATION_MAX_BODY_BYTES, onError: (c) => c.json({ error: "body_too_large" }, 413) });
  const defaultLimit = bodyLimit({ maxSize: lim.maxBodyBytes, onError: (c) => c.json({ error: "body_too_large" }, 413) });
  app.use("*", (c, next) => (c.req.method === "POST" && c.req.path === FOUNDATION_UPLOAD_PATH ? uploadLimit : defaultLimit)(c, next));
  // Per-IP budget on the whole API, so no single client can flood the database or the scrapers,
  // or try many bearer tokens against the cron/admin routes.
  app.use("/v1/*", async (c, next) => {
    const wait = lim.apiLimiter.take(`api:${clientIp((n) => c.req.header(n))}`);
    if (wait) return tooMany(c, wait);
    return next();
  });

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
    const wait = lim.deviceLimiter.take(`dev:${clientIp((n) => c.req.header(n))}`);
    if (wait) return tooMany(c, wait);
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
    else if (!(await store.get(token)) && (await store.size()) >= lim.maxDevices) return c.json({ error: "registrations_full" }, 503);
    else await store.upsert({ apnsToken: token, plans, updatedAt: now().toISOString() });
    return c.body(null, 204);
  });

  if (history) registerHistoryRoutes(app, { ...history, now });
  // Wave 2 (seats): seat reports ride on POST /v1/reports; odds on GET /v1/seats.
  if (reports) registerReportRoutes(app, reports, console, seats ? seatReportHandler(seats) : null);
  if (seats) registerSeatRoutes(app, seats);
  if (forecast) registerForecastRoutes(app, { ...forecast, now });
  if (ai) registerAiRoutes(app, ai);
  if (lastTrain) registerLastTrainRoutes(app, { service: lastTrain, now }); // Wave 2 (evening)
  registerVisitorRoutes(app, { now }); // Wave 3 (visitor): offline pack, static data

  app.notFound((c) => c.json({ error: "not_found" }, 404));
  app.onError((err, c) => {
    console.error("[app] unhandled", err);
    return c.json({ error: "internal" }, 500);
  });
  return app;
}
