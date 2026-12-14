import type { Pusher, PushPayload, PushResult } from "./types.js";

/** Used when APNs credentials are not configured: logs instead of sending. */
export class DryRunPusher implements Pusher {
  readonly name = "dry-run";
  readonly sent: Array<{ token: string; payload: PushPayload }> = [];
  constructor(private readonly logger: Pick<Console, "log"> = console) {}
  async send(token: string, payload: PushPayload): Promise<PushResult> {
    this.sent.push({ token, payload });
    this.logger.log(`[push:dry-run] → ${token.slice(0, 8)}… ${JSON.stringify(payload)}`);
    return { ok: true };
  }
}
