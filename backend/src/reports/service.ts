import { createHash, randomUUID } from "node:crypto";
import { z } from "zod";
import { CROWD_REPORT_KINDS, type CrowdReport } from "../history/types.js";
import { LINES, type LineId } from "../types.js";
import { TokenBucketLimiter } from "./rateLimit.js";
import type { ReportStore } from "./store.js";
import { type ReportSummary, SUMMARY_WINDOW_MINUTES, summarizeReports } from "./summary.js";

export const reportSchema = z.object({
  line: z.enum(LINES),
  kind: z.enum(CROWD_REPORT_KINDS),
  station: z.string().trim().min(1).max(60).optional(),
  deviceId: z.uuid(),
});
export type ReportInput = z.infer<typeof reportSchema>;

export const DUPLICATE_WINDOW_MS = 10 * 60_000;

export type SubmitResult =
  | { ok: true; report: CrowdReport }
  | { ok: false; error: "rate_limited"; retryAfterSec: number }
  | { ok: false; error: "duplicate"; retryAfterSec: number };

/** Opaque, non-reversible id for a device; the raw deviceId is never stored or logged. */
export function hashDeviceId(deviceId: string): string {
  return createHash("sha256").update(`shinkansleep-report:${deviceId.toLowerCase()}`).digest("hex").slice(0, 32);
}

export interface ReportServiceOptions {
  now?: () => Date;
  /** Per device: burst 5, then one report per 2 min. */
  deviceLimiter?: TokenBucketLimiter;
  /** Per client IP: burst 30, then one report per 20 s. */
  ipLimiter?: TokenBucketLimiter;
}

/** Crowd reports: validation lives in the route; this does rate limiting, dedupe, storage and summaries. */
export class ReportService {
  private readonly now: () => Date;
  private readonly deviceLimiter: TokenBucketLimiter;
  private readonly ipLimiter: TokenBucketLimiter;

  constructor(readonly store: ReportStore, opts: ReportServiceOptions = {}) {
    this.now = opts.now ?? (() => new Date());
    const clock = () => this.now().getTime();
    this.deviceLimiter = opts.deviceLimiter ?? new TokenBucketLimiter(5, 1 / 120, clock);
    this.ipLimiter = opts.ipLimiter ?? new TokenBucketLimiter(30, 1 / 20, clock);
  }

  async submit(input: ReportInput, clientIp: string): Promise<SubmitResult> {
    const deviceHash = hashDeviceId(input.deviceId);
    // Check both before consuming either, so a device-limited request does not burn the IP budget.
    const wait = Math.max(this.ipLimiter.check(`ip:${clientIp}`), this.deviceLimiter.check(`dev:${deviceHash}`));
    if (wait > 0) return { ok: false, error: "rate_limited", retryAfterSec: wait };
    this.ipLimiter.take(`ip:${clientIp}`);
    this.deviceLimiter.take(`dev:${deviceHash}`);

    const now = this.now();
    // Strictly within the window: a report exactly 10 min later is accepted.
    const dup = await this.store.findRecent(deviceHash, input.line, input.kind, new Date(now.getTime() - DUPLICATE_WINDOW_MS + 1));
    if (dup) {
      const retryAfterSec = Math.max(1, Math.ceil((Date.parse(dup.receivedAt) + DUPLICATE_WINDOW_MS - now.getTime()) / 1000));
      return { ok: false, error: "duplicate", retryAfterSec };
    }
    const report: CrowdReport = {
      id: randomUUID(),
      receivedAt: now.toISOString(),
      line: input.line,
      kind: input.kind,
      station: input.station ?? null,
      deviceHash,
    };
    await this.store.add(report);
    return { ok: true, report };
  }

  /** Summaries for the given lines over the last 30 minutes (one store query). */
  async summaries(lines: readonly LineId[] = LINES): Promise<ReportSummary[]> {
    const now = this.now();
    const from = new Date(now.getTime() - SUMMARY_WINDOW_MINUTES * 60_000);
    const line = lines.length === 1 ? lines[0] : undefined;
    // `to` is exclusive; include reports stamped exactly now.
    const reports = await this.store.list({ from, to: new Date(now.getTime() + 1), line });
    return lines.map((l) => summarizeReports(reports, l, now));
  }
}
