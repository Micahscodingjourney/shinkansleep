import type { Context, Hono } from "hono";
import { z } from "zod";
import { bearerMatches } from "../http/auth.js";
import type { ReportStore } from "../reports/store.js";
import { LINES } from "../types.js";
import type { HistoryRecorder } from "./recorder.js";
import { ALL_RECORD_TYPES, type HistoryStore } from "./store.js";
import type { HistoryQuery, HistoryRecordType } from "./types.js";

const DAY_MS = 24 * 60 * 60_000;
export const HISTORY_MAX_RANGE_DAYS = 31;
export const HISTORY_MAX_LIMIT = 5000;
export const HISTORY_DEFAULT_LIMIT = 1000;
export const EXPORT_MAX_RANGE_DAYS = 366;

/** ISO-8601 date-time with Z/offset, or a plain date (midnight UTC). */
const isoInstant = z.union([z.iso.datetime({ offset: true }), z.iso.date()]);

export const historyQuerySchema = z.object({
  line: z.enum(LINES).optional(),
  from: isoInstant.optional(),
  to: isoInstant.optional(),
  limit: z.coerce.number().int().min(1).max(HISTORY_MAX_LIMIT).default(HISTORY_DEFAULT_LIMIT),
});

export const exportQuerySchema = z.object({
  from: isoInstant.optional(),
  to: isoInstant.optional(),
  /** Comma list of line,train,weather,notice,report. Default: all. */
  types: z
    .string()
    .regex(/^[a-z,]+$/)
    .transform((s) => s.split(",").filter(Boolean))
    .pipe(z.array(z.enum([...ALL_RECORD_TYPES, "report"] as const)).min(1))
    .optional(),
});

export interface HistoryRouteDeps {
  store: HistoryStore;
  recorder?: HistoryRecorder | null;
  reports?: ReportStore | null;
  exportToken?: string | null;
  cronToken?: string | null;
  now: () => Date;
  logger?: Pick<Console, "error">;
}

type Range = { from: Date; to: Date } | { error: string };

/** Defaults: to = now, from = to − defaultDays. Requires from < to and to − from ≤ maxDays. */
function resolveRange(from: string | undefined, to: string | undefined, now: Date, defaultDays: number, maxDays: number): Range {
  const toD = to ? new Date(to) : now;
  const fromD = from ? new Date(from) : new Date(toD.getTime() - defaultDays * DAY_MS);
  if (fromD.getTime() >= toD.getTime()) return { error: "`from` must be before `to`" };
  if (toD.getTime() - fromD.getTime() > maxDays * DAY_MS) return { error: `range must be at most ${maxDays} days` };
  return { from: fromD, to: toD };
}

const issues = (e: z.ZodError) => e.issues.map((i) => ({ path: i.path.join("."), message: i.message }));

export function registerHistoryRoutes(app: Hono, deps: HistoryRouteDeps): void {
  const { store, now } = deps;
  const logger = deps.logger ?? console;

  const table = (name: string, run: (q: HistoryQuery) => Promise<unknown[]>) => {
    app.get(`/v1/history/${name}`, async (c) => {
      const parsed = historyQuerySchema.safeParse(c.req.query());
      if (!parsed.success) return c.json({ error: "invalid_query", issues: issues(parsed.error) }, 400);
      const { line, limit } = parsed.data;
      const range = resolveRange(parsed.data.from, parsed.data.to, now(), 1, HISTORY_MAX_RANGE_DAYS);
      if ("error" in range) return c.json({ error: "invalid_range", message: range.error }, 400);
      let rows: unknown[];
      try {
        rows = await run({ ...range, line, limit });
      } catch (err) {
        logger.error(`[history] query ${name} failed: ${(err as Error)?.message ?? err}`);
        return c.json({ error: "history_unavailable" }, 503);
      }
      return c.json({
        from: range.from.toISOString(),
        to: range.to.toISOString(),
        line: line ?? null,
        limit,
        count: rows.length,
        truncated: rows.length >= limit,
        storage: store.kind,
        observations: rows,
      });
    });
  };
  table("lines", (q) => store.queryLines(q));
  table("trains", (q) => store.queryTrains(q));
  table("weather", (q) => store.queryWeather(q));
  table("notices", (q) => store.queryNotices(q));

  app.get("/v1/history/export", async (c) => {
    if (!deps.exportToken) return c.json({ error: "not_found" }, 404);
    if (!bearerMatches(c.req.header("authorization"), deps.exportToken)) return unauthorized(c);
    const parsed = exportQuerySchema.safeParse(c.req.query());
    if (!parsed.success) return c.json({ error: "invalid_query", issues: issues(parsed.error) }, 400);
    const range = resolveRange(parsed.data.from, parsed.data.to, now(), 7, EXPORT_MAX_RANGE_DAYS);
    if ("error" in range) return c.json({ error: "invalid_range", message: range.error }, 400);
    const span = { from: range.from, to: range.to };
    const types = new Set(parsed.data.types ?? [...ALL_RECORD_TYPES, "report"]);
    const tableTypes = ALL_RECORD_TYPES.filter((t) => types.has(t)) as HistoryRecordType[];
    const reports = types.has("report") ? deps.reports : null;

    const enc = new TextEncoder();
    async function* lines(): AsyncGenerator<string> {
      try {
        if (tableTypes.length) for await (const rec of store.iterate(span, { types: tableTypes })) {
          yield JSON.stringify({ type: rec.type, ...rec.row }) + "\n";
        }
        if (reports) {
          for (const r of await reports.list(span)) {
            yield JSON.stringify({ type: "report", ...r }) + "\n";
          }
        }
      } catch (err) {
        logger.error(`[history] export failed: ${(err as Error)?.message ?? err}`);
        yield JSON.stringify({ type: "error", error: "export_incomplete" }) + "\n";
      }
    }
    const it = lines();
    const body = new ReadableStream<Uint8Array>({
      async pull(ctrl) {
        const next = await it.next();
        if (next.done) ctrl.close();
        else ctrl.enqueue(enc.encode(next.value));
      },
      async cancel() {
        await it.return(undefined);
      },
    });
    return new Response(body, {
      status: 200,
      headers: {
        "Content-Type": "application/x-ndjson; charset=utf-8",
        "Cache-Control": "no-store",
        "Content-Disposition": `attachment; filename="shinkansleep-history-${range.from.toISOString().slice(0, 10)}_${range.to.toISOString().slice(0, 10)}.ndjson"`,
      },
    });
  });

  const tick = async (c: Context) => {
    if (!deps.cronToken) return c.json({ error: "not_found" }, 404);
    if (!bearerMatches(c.req.header("authorization"), deps.cronToken)) return unauthorized(c);
    if (!deps.recorder) return c.json({ error: "recorder_disabled" }, 503);
    const result = await deps.recorder.runOnce();
    return c.json({ ok: result.errors.length === 0, storage: store.kind, result });
  };
  app.get("/v1/cron/tick", tick);
  app.post("/v1/cron/tick", tick);
}

function unauthorized(c: Context) {
  c.header("WWW-Authenticate", 'Bearer realm="shinkansleep"');
  return c.json({ error: "unauthorized" }, 401);
}
