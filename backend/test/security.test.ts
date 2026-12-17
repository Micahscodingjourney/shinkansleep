import { describe, expect, it } from "vitest";
import { StatusAggregator } from "../src/aggregator.js";
import { type AppLimits, createApp } from "../src/app.js";
import { loadConfig } from "../src/config.js";
import { TokenBucketLimiter } from "../src/reports/rateLimit.js";
import { InMemoryDeviceStore } from "../src/store/devices.js";
import { FakeProvider, quiet, status } from "./helpers.js";

function setup(limits: Partial<AppLimits> = {}) {
  const p = new FakeProvider("jreast", ["tohoku"], () => [status("tohoku", "normal", null, "jreast")]);
  const store = new InMemoryDeviceStore();
  const app = createApp({ aggregator: new StatusAggregator([p], { logger: quiet }), store, limits });
  return { app, store };
}

const token = (i: number) => i.toString(16).padStart(64, "0");
const register = (t: string, ip = "1.2.3.4") => ({
  method: "POST",
  headers: { "Content-Type": "application/json", "CF-Connecting-IP": ip },
  body: JSON.stringify({ apnsToken: t, plans: [{ planId: "p", line: "tohoku", normalWakeAt: "2026-12-16T06:00:00+09:00" }] }),
});

describe("security hardening", () => {
  it("sends hardening headers", async () => {
    const res = await setup().app.request("/privacy");
    expect(res.headers.get("x-content-type-options")).toBe("nosniff");
    expect(res.headers.get("x-frame-options")).toBe("SAMEORIGIN");
    expect(res.headers.get("strict-transport-security")).toContain("max-age=31536000");
    expect(res.headers.get("content-security-policy")).toContain("default-src 'none'");
  });

  it("only lets browsers read the API cross-origin", async () => {
    const res = await setup().app.request("/v1/devices", {
      method: "OPTIONS",
      headers: { Origin: "https://evil.example", "Access-Control-Request-Method": "POST" },
    });
    expect(res.headers.get("access-control-allow-methods")).toBe("GET,HEAD");
  });

  it("rejects oversized bodies", async () => {
    const { app } = setup({ maxBodyBytes: 1024 });
    const res = await app.request("/v1/devices", { method: "POST", headers: { "Content-Type": "application/json" }, body: "x".repeat(4096) });
    expect(res.status).toBe(413);
  });

  it("rate-limits each IP across the API", async () => {
    const { app } = setup({ apiLimiter: new TokenBucketLimiter(3, 0.001) });
    const get = (ip: string) => app.request("/v1/status", { headers: { "CF-Connecting-IP": ip } });
    for (let i = 0; i < 3; i++) expect((await get("9.9.9.9")).status).toBe(200);
    const blocked = await get("9.9.9.9");
    expect(blocked.status).toBe(429);
    expect(Number(blocked.headers.get("retry-after"))).toBeGreaterThan(0);
    expect((await get("8.8.8.8")).status).toBe(200);
  });

  it("rate-limits device registrations per IP", async () => {
    const { app } = setup({ deviceLimiter: new TokenBucketLimiter(2, 0.001) });
    expect((await app.request("/v1/devices", register(token(1)))).status).toBe(204);
    expect((await app.request("/v1/devices", register(token(2)))).status).toBe(204);
    expect((await app.request("/v1/devices", register(token(3)))).status).toBe(429);
  });

  it("caps the number of stored devices but still lets known ones update", async () => {
    const { app, store } = setup({ maxDevices: 2 });
    expect((await app.request("/v1/devices", register(token(1)))).status).toBe(204);
    expect((await app.request("/v1/devices", register(token(2)))).status).toBe(204);
    expect((await app.request("/v1/devices", register(token(3)))).status).toBe(503);
    expect((await app.request("/v1/devices", register(token(1)))).status).toBe(204);
    expect(await store.size()).toBe(2);
  });

  it("refuses short shared secrets", () => {
    const warnings: string[] = [];
    const cfg = loadConfig({ CRON_TOKEN: "hunter2", ADMIN_TOKEN: "a".repeat(64) }, (m) => warnings.push(m));
    expect(cfg.cronToken).toBeNull();
    expect(cfg.adminToken).toBe("a".repeat(64));
    expect(warnings.join("\n")).toContain("CRON_TOKEN");
  });
});
