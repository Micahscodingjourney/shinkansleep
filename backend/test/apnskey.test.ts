import { generateKeyPairSync } from "node:crypto";
import { describe, expect, it } from "vitest";
import { parseApnsKey } from "../src/push/apns.js";
import { buildPusher } from "../src/services.js";
import { loadConfig } from "../src/config.js";

const { privateKey } = generateKeyPairSync("ec", { namedCurve: "prime256v1" });
const pem = privateKey.export({ type: "pkcs8", format: "pem" }).toString();
const body = pem.replace(/-----[A-Z ]+-----/g, "").replace(/\s+/g, "");
const expected = privateKey.export({ type: "pkcs8", format: "der" }).toString("hex");
const der = (raw: string) => parseApnsKey(raw).export({ type: "pkcs8", format: "der" }).toString("hex");

describe("parseApnsKey", () => {
  it.each([
    ["the .p8 file as is", pem],
    ["CRLF line endings", pem.replace(/\n/g, "\r\n")],
    ["literal \\n sequences", pem.trim().replace(/\n/g, "\\n")],
    ["newlines collapsed to spaces", pem.trim().replace(/\n/g, " ")],
    ["no separators at all", pem.trim().replace(/\n/g, "")],
    ["wrapped in quotes", `"${pem.trim().replace(/\n/g, "\\n")}"`],
    ["base64 of the whole file", Buffer.from(pem).toString("base64")],
    ["just the base64 body", body],
  ])("accepts %s", (_name, raw) => {
    expect(der(raw)).toBe(expected);
  });

  it("rejects junk without echoing it", () => {
    expect(() => parseApnsKey("not a key!! secret-ish")).toThrow(/APNS_KEY_P8/);
    try {
      parseApnsKey("not a key!! secret-ish");
    } catch (e) {
      expect(String(e)).not.toContain("secret-ish");
    }
    expect(() => parseApnsKey("QUJD")).toThrow(/APNS_KEY_P8/);
  });
});

describe("buildPusher", () => {
  it("falls back to dry-run and logs when the key is bad, instead of crashing", () => {
    const errors: string[] = [];
    const cfg = loadConfig({ APNS_KEY_ID: "K", APNS_TEAM_ID: "T", APNS_KEY_P8: "garbage" });
    const pusher = buildPusher(cfg, { error: (m: string) => errors.push(m) });
    expect(pusher.name).toBe("dry-run");
    expect(errors.join()).toMatch(/APNs disabled/);
  });

  it("uses APNs with a good key", () => {
    const cfg = loadConfig({ APNS_KEY_ID: "K", APNS_TEAM_ID: "T", APNS_KEY_P8: pem.replace(/\n/g, " ") });
    const pusher = buildPusher(cfg);
    expect(pusher.name).toBe("apns");
    pusher.close?.();
  });
});
