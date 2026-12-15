import { Hono } from "hono";
import { cors } from "hono/cors";
import { z } from "zod";
import type { StatusAggregator } from "./aggregator.js";
import type { DeviceStore } from "./store/devices.js";
import { privacyPage, supportPage } from "./pages.js";
import { isLineId, LINES } from "./types.js";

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
}

export function createApp({ aggregator, store, now = () => new Date(), supportEmail = null }: AppDeps) {
  const app = new Hono();
  app.use("*", cors());

  app.get("/healthz", (c) => c.json({ ok: true }));

  app.get("/privacy", (c) => c.html(privacyPage(supportEmail)));
  app.get("/support", (c) => c.html(supportPage(supportEmail)));

  app.get("/v1/status", async (c) => {
    const snap = await aggregator.getAll();
    c.header("Cache-Control", "public, max-age=30");
    return c.json(snap);
  });

  app.get("/v1/status/:line", async (c) => {
    const line = c.req.param("line");
    if (!isLineId(line)) return c.json({ error: "unknown_line", validLines: LINES }, 404);
    c.header("Cache-Control", "public, max-age=30");
    return c.json(await aggregator.get(line));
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

  app.notFound((c) => c.json({ error: "not_found" }, 404));
  app.onError((err, c) => {
    console.error("[app] unhandled", err);
    return c.json({ error: "internal" }, 500);
  });
  return app;
}
