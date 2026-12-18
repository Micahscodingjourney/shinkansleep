import type { StatusAggregator } from "../aggregator.js";
import type { DeviceStore } from "../store/devices.js";
import type { LineId, LineStatus } from "../types.js";
import { type Pusher, silentPayload } from "./types.js";

export interface PushSchedulerOptions {
  intervalMs?: number; // default 60 s
  windowMs?: number; // default 2 h before normalWakeAt
  /** Plans whose normalWakeAt is older than this are pruned. Default 1 h. */
  pruneAfterMs?: number;
  now?: () => Date;
  logger?: Pick<Console, "log" | "warn">;
}

/** What the app is assumed to know before we ever push: nothing unusual. */
const BASELINE = "normal:null";
const signature = (s: Pick<LineStatus, "kind" | "delayMinutes">) => `${s.kind}:${s.delayMinutes ?? "null"}`;

/**
 * Every tick: for each device with a plan whose normalWakeAt is within the next 2 h, compare the
 * plan line's status with what we last pushed to that device for that line, and send a silent
 * push when kind or delayMinutes changed.
 *
 * Change detection rules (per device+line):
 *  - Initial assumption is "normal, no delay" (the app's alarm is at normal time anyway), so a line
 *    that is already delayed when the window opens triggers a push; a normal line does not.
 *  - "unknown" is only pushed when it replaces a non-normal state we previously pushed (so the app
 *    falls back to the safe normal wake time); flapping fetch errors on a normal line are silent.
 */
export class PushScheduler {
  private readonly lastSent = new Map<string, string>();
  private timer: NodeJS.Timeout | null = null;
  private running = false;
  private readonly intervalMs: number;
  private readonly windowMs: number;
  private readonly pruneAfterMs: number;
  private readonly now: () => Date;
  private readonly logger: Pick<Console, "log" | "warn">;

  constructor(
    private readonly store: DeviceStore,
    private readonly aggregator: Pick<StatusAggregator, "getAll">,
    private readonly pusher: Pusher,
    opts: PushSchedulerOptions = {},
  ) {
    this.intervalMs = opts.intervalMs ?? 60_000;
    this.windowMs = opts.windowMs ?? 2 * 60 * 60_000;
    this.pruneAfterMs = opts.pruneAfterMs ?? 60 * 60_000;
    this.now = opts.now ?? (() => new Date());
    this.logger = opts.logger ?? console;
  }

  start(): void {
    if (this.timer) return;
    this.timer = setInterval(() => void this.tick(), this.intervalMs);
    this.timer.unref();
  }

  stop(): void {
    if (this.timer) clearInterval(this.timer);
    this.timer = null;
  }

  /** One pass. Returns the number of pushes sent. Safe to call manually (tests). */
  async tick(): Promise<number> {
    if (this.running) return 0; // never overlap
    this.running = true;
    try {
      return await this.doTick();
    } catch (err) {
      this.logger.warn(`[push] tick failed: ${(err as Error).message}`);
      return 0;
    } finally {
      this.running = false;
    }
  }

  private async doTick(): Promise<number> {
    const now = this.now().getTime();
    const devices = await this.store.list();
    const due: Array<{ token: string; line: LineId }> = [];

    for (const d of devices) {
      // prune old plans
      const live = d.plans.filter((p) => Date.parse(p.normalWakeAt) >= now - this.pruneAfterMs);
      if (live.length !== d.plans.length) {
        if (live.length === 0) {
          await this.store.remove(d.apnsToken);
          this.forget(d.apnsToken);
        } else await this.store.upsert({ ...d, plans: live });
      }
      const lines = new Set<LineId>();
      for (const p of live) {
        const wake = Date.parse(p.normalWakeAt);
        if (wake >= now && wake - now <= this.windowMs) lines.add(p.line);
      }
      for (const line of lines) due.push({ token: d.apnsToken, line });
    }
    if (due.length === 0) return 0;

    const snap = await this.aggregator.getAll();
    let sent = 0;
    for (const { token, line } of due) {
      const status = snap.lines.find((s) => s.line === line);
      if (!status) continue;
      const key = `${token}|${line}`;
      const prev = this.lastSent.get(key) ?? BASELINE;
      const sig = signature(status);
      if (sig === prev) continue;
      if (status.kind === "unknown" && prev.startsWith("normal:")) continue;

      const res = await this.pusher.send(token, silentPayload(line, status.kind, status.delayMinutes));
      if (res.ok) {
        this.lastSent.set(key, sig);
        sent++;
      } else {
        this.logger.warn(`[push] ${line} → ${token.slice(0, 8)}… failed: ${res.status ?? ""} ${res.reason ?? ""}`);
        if (res.unregistered) {
          await this.store.remove(token);
          this.forget(token);
        }
      }
    }
    if (sent) this.logger.log(`[push] sent ${sent} push(es)`);
    return sent;
  }

  // Wave 2 (positions): silent push when an unofficial early-trouble signal starts on a line (src/anomaly/).
  // Informational: the payload carries the official status unchanged plus `signal`, so the app refreshes and
  // shows the card; nothing moves an alarm on it. Devices whose plan on the line is between `windowMs` before
  // and `pruneAfterMs` after its normal wake time are woken. Returns the number sent.
  async pushSignal(line: LineId, signal: { kind: "stalled" | "gap"; p: number }): Promise<number> {
    const now = this.now().getTime();
    const tokens = (await this.store.list())
      .filter((d) => d.plans.some((p) => p.line === line && Date.parse(p.normalWakeAt) - now <= this.windowMs && now - Date.parse(p.normalWakeAt) <= this.pruneAfterMs))
      .map((d) => d.apnsToken);
    if (!tokens.length) return 0;
    const status = (await this.aggregator.getAll()).lines.find((s) => s.line === line);
    if (!status) return 0;
    let sent = 0;
    for (const token of tokens) {
      const payload = silentPayload(line, status.kind, status.delayMinutes);
      payload.shinkansleep.signal = signal;
      const res = await this.pusher.send(token, payload);
      if (res.ok) sent++;
      else if (res.unregistered) {
        await this.store.remove(token);
        this.forget(token);
      }
    }
    if (sent) this.logger.log(`[push] ${line}: early-trouble signal sent to ${sent} device(s)`);
    return sent;
  }

  private forget(token: string): void {
    for (const k of this.lastSent.keys()) if (k.startsWith(`${token}|`)) this.lastSent.delete(k);
  }
}
