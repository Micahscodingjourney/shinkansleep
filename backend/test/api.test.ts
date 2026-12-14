import { describe, expect, it } from "vitest";
import { StatusAggregator } from "../src/aggregator.js";
import { createApp } from "../src/app.js";
import { InMemoryDeviceStore } from "../src/store/devices.js";
import { LINES } from "../src/types.js";
import { FakeProvider, quiet, status } from "./helpers.js";

const TOKEN = "a1b2c3d4".repeat(8);

function setup(fail = false) {
  const p = new FakeProvider("jreast", ["tohoku", "akita"], () => {
    if (fail) throw new Error("down");
    return [status("tohoku", "delayed", 25, "jreast"), status("akita", "normal", null, "jreast")];
  });
  const store = new InMemoryDeviceStore();
  const app = createApp({ aggregator: new StatusAggregator([p], { logger: quiet }), store });
  return { app, store };
}

const post = (body: unknown) => ({
  method: "POST",
  headers: { "Content-Type": "application/json" },
  body: typeof body === "string" ? body : JSON.stringify(body),
});

describe("API", () => {
  it("GET /healthz", async () => {
    const res = await setup().app.request("/healthz");
    expect(res.status).toBe(200);
    expect(await res.json()).toEqual({ ok: true });
  });

  it("GET /v1/status returns all lines in contract shape", async () => {
    const res = await setup().app.request("/v1/status");
    expect(res.status).toBe(200);
    const body = (await res.json()) as { generatedAt: string; lines: Array<Record<string, unknown>> };
    expect(new Date(body.generatedAt).toISOString()).toBe(body.generatedAt);
    expect(body.lines.map((l) => l.line)).toEqual([...LINES]);
    for (const l of body.lines) {
      expect(Object.keys(l).sort()).toEqual(["delayMinutes", "fetchedAt", "kind", "line", "message", "source"]);
    }
  });

  it("GET /v1/status/:line", async () => {
    const res = await setup().app.request("/v1/status/tohoku");
    expect(res.status).toBe(200);
    expect(await res.json()).toMatchObject({ line: "tohoku", kind: "delayed", delayMinutes: 25, source: "jreast" });
  });

  it("GET /v1/status/:line 404 for unknown line", async () => {
    const res = await setup().app.request("/v1/status/maglev");
    expect(res.status).toBe(404);
  });

  it("provider failure is 200 with unknown, never 500", async () => {
    const res = await setup(true).app.request("/v1/status/tohoku");
    expect(res.status).toBe(200);
    expect(((await res.json()) as { kind: string }).kind).toBe("unknown");
  });

  it("CORS headers present", async () => {
    const res = await setup().app.request("/v1/status", { headers: { Origin: "https://example.com" } });
    expect(res.headers.get("access-control-allow-origin")).toBe("*");
  });

  it("POST /v1/devices stores registration → 204", async () => {
    const { app, store } = setup();
    const res = await app.request(
      "/v1/devices",
      post({ apnsToken: TOKEN.toUpperCase(), plans: [{ planId: "p1", line: "tohoku", normalWakeAt: "2026-12-15T06:00:00Z" }] }),
    );
    expect(res.status).toBe(204);
    const d = await store.get(TOKEN);
    expect(d?.plans).toEqual([{ planId: "p1", line: "tohoku", normalWakeAt: "2026-12-15T06:00:00Z" }]);
  });

  it("POST /v1/devices with empty plans unregisters", async () => {
    const { app, store } = setup();
    await app.request("/v1/devices", post({ apnsToken: TOKEN, plans: [{ planId: "p1", line: "tohoku", normalWakeAt: "2026-12-15T06:00:00+09:00" }] }));
    expect(await store.get(TOKEN)).toBeDefined();
    const res = await app.request("/v1/devices", post({ apnsToken: TOKEN, plans: [] }));
    expect(res.status).toBe(204);
    expect(await store.get(TOKEN)).toBeUndefined();
  });

  it.each([
    ["not json", "{"],
    ["missing plans", { apnsToken: TOKEN }],
    ["non-hex token", { apnsToken: "zz-not-hex", plans: [] }],
    ["bad line", { apnsToken: TOKEN, plans: [{ planId: "p", line: "maglev", normalWakeAt: "2026-12-15T06:00:00Z" }] }],
    ["bad date", { apnsToken: TOKEN, plans: [{ planId: "p", line: "tohoku", normalWakeAt: "tomorrow 6am" }] }],
  ])("POST /v1/devices 400 on %s", async (_n, body) => {
    const res = await setup().app.request("/v1/devices", post(body));
    expect(res.status).toBe(400);
  });

  it("serves the privacy and support pages for the App Store listing", async () => {
    const store = new InMemoryDeviceStore();
    const p = new FakeProvider("jreast", ["tohoku"], () => []);
    const app = createApp({ aggregator: new StatusAggregator([p], { logger: quiet }), store, supportEmail: "help@<x>.test" });
    for (const path of ["/privacy", "/support"]) {
      const res = await app.request(path);
      expect(res.status).toBe(200);
      expect(res.headers.get("content-type")).toContain("text/html");
      const html = await res.text();
      expect(html).toContain("help@&#60;x&#62;.test");
      expect(html).not.toContain("help@<x>");
    }
  });
});
