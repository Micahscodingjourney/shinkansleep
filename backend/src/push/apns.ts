import { connect, type ClientHttp2Session, constants } from "node:http2";
import { createPrivateKey, sign, type KeyObject } from "node:crypto";
import type { Pusher, PushPayload, PushResult } from "./types.js";

export interface ApnsConfig {
  keyId: string;
  teamId: string;
  /** Contents of the .p8 file (PEM). Literal "\n" sequences are accepted. */
  keyP8: string;
  bundleId: string;
  env: "sandbox" | "production";
}

export const APNS_HOSTS = {
  sandbox: "https://api.sandbox.push.apple.com",
  production: "https://api.push.apple.com",
} as const;

const b64url = (b: Buffer | string) => Buffer.from(b).toString("base64url");

/** ES256 provider token per Apple "Establishing a token-based connection to APNs". */
export function makeApnsJwt(keyId: string, teamId: string, key: KeyObject, issuedAt: Date = new Date()): string {
  const header = b64url(JSON.stringify({ alg: "ES256", kid: keyId }));
  const claims = b64url(JSON.stringify({ iss: teamId, iat: Math.floor(issuedAt.getTime() / 1000) }));
  const input = `${header}.${claims}`;
  const sig = sign("sha256", Buffer.from(input), { key, dsaEncoding: "ieee-p1363" });
  return `${input}.${b64url(sig)}`;
}

/** APNs over HTTP/2 with token auth. Reuses one HTTP/2 session; refreshes the JWT every 50 min. */
export class ApnsPusher implements Pusher {
  readonly name = "apns";
  private readonly key: KeyObject;
  private session: ClientHttp2Session | null = null;
  private jwt: { token: string; at: number } | null = null;

  constructor(private readonly cfg: ApnsConfig, private readonly now: () => Date = () => new Date()) {
    this.key = createPrivateKey(cfg.keyP8.replace(/\\n/g, "\n"));
  }

  private bearer(): string {
    const t = this.now().getTime();
    if (!this.jwt || t - this.jwt.at > 50 * 60_000) {
      this.jwt = { token: makeApnsJwt(this.cfg.keyId, this.cfg.teamId, this.key, this.now()), at: t };
    }
    return this.jwt.token;
  }

  private getSession(): ClientHttp2Session {
    if (this.session && !this.session.closed && !this.session.destroyed) return this.session;
    const s = connect(APNS_HOSTS[this.cfg.env]);
    s.on("error", () => {
      /* surfaced per-request; drop session so it is recreated */
      this.session = null;
    });
    s.on("goaway", () => {
      this.session = null;
    });
    s.unref();
    this.session = s;
    return s;
  }

  send(deviceToken: string, payload: PushPayload): Promise<PushResult> {
    const body = JSON.stringify(payload);
    return new Promise<PushResult>((resolve) => {
      let req;
      try {
        req = this.getSession().request({
          [constants.HTTP2_HEADER_METHOD]: "POST",
          [constants.HTTP2_HEADER_PATH]: `/3/device/${deviceToken}`,
          authorization: `bearer ${this.bearer()}`,
          "apns-topic": this.cfg.bundleId,
          "apns-push-type": "background",
          "apns-priority": "5", // required for background pushes
          "apns-expiration": String(Math.floor(this.now().getTime() / 1000) + 30 * 60),
          "content-type": "application/json",
          "content-length": Buffer.byteLength(body),
        });
      } catch (err) {
        this.session = null;
        resolve({ ok: false, reason: (err as Error).message });
        return;
      }
      let status = 0;
      let data = "";
      req.setEncoding("utf8");
      req.setTimeout(10_000, () => req.close(constants.NGHTTP2_CANCEL));
      req.on("response", (h) => {
        status = Number(h[constants.HTTP2_HEADER_STATUS]);
      });
      req.on("data", (c: string) => (data += c));
      req.on("error", (err) => resolve({ ok: false, reason: err.message }));
      req.on("close", () => {
        if (status === 200) return resolve({ ok: true, status });
        let reason = data || (status ? `HTTP ${status}` : "no response");
        try {
          reason = (JSON.parse(data) as { reason?: string }).reason ?? reason;
        } catch {
          /* keep raw */
        }
        const unregistered = status === 410 || reason === "BadDeviceToken" || reason === "Unregistered";
        resolve({ ok: false, status, reason, unregistered });
      });
      req.end(body);
    });
  }

  close(): void {
    this.session?.close();
    this.session = null;
  }
}
