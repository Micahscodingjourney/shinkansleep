import { generateKeyPairSync, verify } from "node:crypto";
import { describe, expect, it } from "vitest";
import type { StatusAggregator } from "../src/aggregator.js";
import { makeApnsJwt } from "../src/push/apns.js";
import { DryRunPusher } from "../src/push/dryrun.js";
import { PushScheduler } from "../src/push/scheduler.js";
import type { Pusher, PushPayload, PushResult } from "../src/push/types.js";
import { InMemoryDeviceStore } from "../src/store/devices.js";
import type { LineStatus } from "../src/types.js";
import { quiet, status } from "./helpers.js";

const NOW = Date.parse("2026-12-14T20:00:00Z");
const TOKEN = "ab".repeat(32);
const iso = (ms: number) => new Date(ms).toISOString();

function harness() {
  let t = NOW;
  let lines: LineStatus[] = [status("tohoku", "normal"), status("akita", "normal")];
  const store = new InMemoryDeviceStore();
  const pusher = new DryRunPusher(quiet);
  const aggregator = { getAll: async () => ({ generatedAt: iso(t), lines }) } as Pick<StatusAggregator, "getAll">;
  const sched = new PushScheduler(store, aggregator, pusher, { now: () => new Date(t), logger: quiet });
  return {
    store, pusher, sched,
    set: (l: LineStatus[]) => (lines = l),
    advance: (ms: number) => (t += ms),
    payloads: () => pusher.sent.map((s) => s.payload.shinkansleep),
  };
}

describe("PushScheduler change detection", () => {
  it("no push for normal status; pushes on change; dedupes unchanged; pushes delay change and recovery", async () => {
    const h = harness();
    await h.store.upsert({ apnsToken: TOKEN, updatedAt: iso(NOW), plans: [{ planId: "p", line: "tohoku", normalWakeAt: iso(NOW + 60 * 60_000) }] });

    expect(await h.sched.tick()).toBe(0);
    h.set([status("tohoku", "delayed", 30)]);
    expect(await h.sched.tick()).toBe(1);
    expect(await h.sched.tick()).toBe(0);
    h.set([status("tohoku", "delayed", 50)]);
    expect(await h.sched.tick()).toBe(1);
    h.set([status("tohoku", "normal")]);
    expect(await h.sched.tick()).toBe(1);
    expect(h.payloads()).toEqual([
      { line: "tohoku", kind: "delayed", delayMinutes: 30 },
      { line: "tohoku", kind: "delayed", delayMinutes: 50 },
      { line: "tohoku", kind: "normal", delayMinutes: null },
    ]);
    expect(h.pusher.sent[0]!.payload.aps).toEqual({ "content-available": 1 });
    expect(h.pusher.sent[0]!.token).toBe(TOKEN);
  });

  it("only acts within 2 h before normalWakeAt", async () => {
    const h = harness();
    h.set([status("tohoku", "delayed", 40)]);
    await h.store.upsert({ apnsToken: TOKEN, updatedAt: iso(NOW), plans: [{ planId: "p", line: "tohoku", normalWakeAt: iso(NOW + 3 * 60 * 60_000) }] });
    expect(await h.sched.tick()).toBe(0);
    h.advance(61 * 60_000); // now 1h59m before wake
    expect(await h.sched.tick()).toBe(1);
    h.advance(2 * 60 * 60_000); // past wake
    h.set([status("tohoku", "suspended")]);
    expect(await h.sched.tick()).toBe(0);
  });

  it("unknown is silent after normal but pushed after a delay (fail safe)", async () => {
    const h = harness();
    await h.store.upsert({ apnsToken: TOKEN, updatedAt: iso(NOW), plans: [{ planId: "p", line: "tohoku", normalWakeAt: iso(NOW + 30 * 60_000) }] });
    h.set([status("tohoku", "unknown")]);
    expect(await h.sched.tick()).toBe(0);
    h.set([status("tohoku", "delayed", 30)]);
    expect(await h.sched.tick()).toBe(1);
    h.set([status("tohoku", "unknown")]);
    expect(await h.sched.tick()).toBe(1);
    expect(h.payloads().at(-1)).toEqual({ line: "tohoku", kind: "unknown", delayMinutes: null });
  });

  it("one push per device+line even with several plans; tracks lines independently", async () => {
    const h = harness();
    await h.store.upsert({
      apnsToken: TOKEN, updatedAt: iso(NOW),
      plans: [
        { planId: "a", line: "tohoku", normalWakeAt: iso(NOW + 30 * 60_000) },
        { planId: "b", line: "tohoku", normalWakeAt: iso(NOW + 45 * 60_000) },
        { planId: "c", line: "akita", normalWakeAt: iso(NOW + 50 * 60_000) },
      ],
    });
    h.set([status("tohoku", "delayed", 30), status("akita", "suspended")]);
    expect(await h.sched.tick()).toBe(2);
    h.set([status("tohoku", "delayed", 30), status("akita", "normal")]);
    expect(await h.sched.tick()).toBe(1);
  });

  it("drops devices APNs reports as unregistered; retries other failures", async () => {
    const results: PushResult[] = [{ ok: false, status: 500, reason: "InternalServerError" }, { ok: false, status: 410, reason: "Unregistered", unregistered: true }];
    const store = new InMemoryDeviceStore();
    const sent: PushPayload[] = [];
    const pusher: Pusher = { name: "fake", send: async (_t, p) => (sent.push(p), results.shift()!) };
    const sched = new PushScheduler(store, { getAll: async () => ({ generatedAt: iso(NOW), lines: [status("tohoku", "delayed", 30)] }) }, pusher, {
      now: () => new Date(NOW), logger: quiet,
    });
    await store.upsert({ apnsToken: TOKEN, updatedAt: iso(NOW), plans: [{ planId: "p", line: "tohoku", normalWakeAt: iso(NOW + 30 * 60_000) }] });
    expect(await sched.tick()).toBe(0);
    expect(await store.get(TOKEN)).toBeDefined();
    expect(await sched.tick()).toBe(0);
    expect(sent).toHaveLength(2); // retried after the 500
    expect(await store.get(TOKEN)).toBeUndefined();
  });

  it("prunes plans older than 1 h", async () => {
    const h = harness();
    await h.store.upsert({ apnsToken: TOKEN, updatedAt: iso(NOW), plans: [{ planId: "p", line: "tohoku", normalWakeAt: iso(NOW - 2 * 60 * 60_000) }] });
    await h.sched.tick();
    expect(await h.store.get(TOKEN)).toBeUndefined();
  });
});

describe("APNs JWT", () => {
  it("is a valid ES256 JWT with kid/iss/iat", () => {
    const { privateKey, publicKey } = generateKeyPairSync("ec", { namedCurve: "P-256" });
    const jwt = makeApnsJwt("KEY123", "TEAM456", privateKey, new Date(NOW));
    const [h, c, s] = jwt.split(".") as [string, string, string];
    expect(JSON.parse(Buffer.from(h, "base64url").toString())).toEqual({ alg: "ES256", kid: "KEY123" });
    expect(JSON.parse(Buffer.from(c, "base64url").toString())).toEqual({ iss: "TEAM456", iat: NOW / 1000 });
    const sig = Buffer.from(s, "base64url");
    expect(sig).toHaveLength(64); // raw r||s, not DER
    expect(verify("sha256", Buffer.from(`${h}.${c}`), { key: publicKey, dsaEncoding: "ieee-p1363" }, sig)).toBe(true);
  });
});
