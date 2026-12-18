import { z } from "zod";
import { isLineId } from "../../types.js";
import { HOUR_MS, MIN_MS } from "../time.js";
import {
  FOUNDATION_MAX_AGE_H,
  FOUNDATION_MAX_HINDCAST_HORIZON_H,
  FOUNDATION_MAX_HINDCASTS,
  FOUNDATION_MAX_HORIZON_H,
  FOUNDATION_MAX_VALUE_MIN,
  FOUNDATION_MIN_HORIZON_H,
  FOUNDATION_SCHEMA_VERSION,
  type FoundationUpload,
} from "./types.js";

/**
 * Validation of `POST /v1/admin/foundation-forecast`: first the JSON shape (zod), then the semantics a schema
 * cannot express. Anything wrong rejects the whole upload (400 with every issue): a half-valid set is never
 * stored, and the previous set keeps serving.
 */

const iso = z.iso.datetime({ offset: true });
const row = z.array(z.number()).min(1).max(99);
const run = z.object({
  issuedAt: iso,
  lines: z.record(z.string(), z.array(row).min(1).max(400)),
});

export const uploadSchema = z.object({
  schemaVersion: z.literal(FOUNDATION_SCHEMA_VERSION),
  model: z.string().regex(/^[a-z0-9][a-z0-9._-]{0,47}$/, "lowercase id, e.g. chronos-bolt-small"),
  modelRevision: z.string().max(80).nullable().optional(),
  createdAt: iso,
  stepMinutes: z.union([z.literal(15), z.literal(30), z.literal(60)]),
  quantileLevels: z.array(z.number().gt(0).lt(1)).min(3).max(99),
  forecast: run,
  hindcasts: z.array(run).max(FOUNDATION_MAX_HINDCASTS),
});

export interface UploadIssue {
  path: string;
  message: string;
}

export type UploadResult = { ok: true; upload: FoundationUpload } | { ok: false; issues: UploadIssue[] };

const MAX_ISSUES = 20;

/** Validate an upload against the schema, the horizon rules and monotone quantiles. `now` bounds the issue time. */
export function validateUpload(body: unknown, now: Date): UploadResult {
  const parsed = uploadSchema.safeParse(body);
  if (!parsed.success) return { ok: false, issues: parsed.error.issues.slice(0, MAX_ISSUES).map((i) => ({ path: i.path.join("."), message: i.message })) };
  const u = parsed.data;
  const issues: UploadIssue[] = [];
  const add = (path: string, message: string) => {
    if (issues.length < MAX_ISSUES) issues.push({ path, message });
  };
  const levels = u.quantileLevels;
  for (let i = 1; i < levels.length; i++) if (!(levels[i]! > levels[i - 1]!)) add(`quantileLevels.${i}`, "levels must be strictly increasing");
  const K = levels.length;
  const stepMs = u.stepMinutes * MIN_MS;

  const checkRun = (r: (typeof u)["forecast"], path: string, minSteps: number, maxSteps: number) => {
    const t0 = Date.parse(r.issuedAt);
    if (t0 % stepMs !== 0) add(`${path}.issuedAt`, `must be aligned to ${u.stepMinutes} min (UTC)`);
    const lines = Object.entries(r.lines);
    if (!lines.length) add(`${path}.lines`, "no lines");
    for (const [line, rows] of lines) {
      const p = `${path}.lines.${line}`;
      if (!isLineId(line)) {
        add(p, "unknown line id");
        continue;
      }
      if (rows.length < minSteps || rows.length > maxSteps) add(p, `horizon must be ${minSteps}-${maxSteps} steps of ${u.stepMinutes} min, got ${rows.length}`);
      for (let k = 0; k < rows.length; k++) {
        const q = rows[k]!;
        if (q.length !== K) {
          add(`${p}.${k}`, `expected ${K} quantiles, got ${q.length}`);
          continue;
        }
        for (let j = 0; j < K; j++) {
          const v = q[j]!;
          if (!Number.isFinite(v) || v < 0 || v > FOUNDATION_MAX_VALUE_MIN) add(`${p}.${k}.${j}`, `value must be in [0, ${FOUNDATION_MAX_VALUE_MIN}]`);
          else if (j > 0 && v < q[j - 1]!) add(`${p}.${k}.${j}`, "quantiles must be non-decreasing across levels");
        }
      }
    }
  };

  const perHour = 60 / u.stepMinutes;
  checkRun(u.forecast, "forecast", FOUNDATION_MIN_HORIZON_H * perHour, FOUNDATION_MAX_HORIZON_H * perHour);
  const issued = Date.parse(u.forecast.issuedAt);
  if (issued < now.getTime() - FOUNDATION_MAX_AGE_H * HOUR_MS || issued > now.getTime() + HOUR_MS) {
    add("forecast.issuedAt", `must be within the last ${FOUNDATION_MAX_AGE_H} h`);
  }
  const seen = new Set<number>();
  u.hindcasts.forEach((h, i) => {
    checkRun(h, `hindcasts.${i}`, 1, FOUNDATION_MAX_HINDCAST_HORIZON_H * perHour);
    const t = Date.parse(h.issuedAt);
    if (seen.has(t)) add(`hindcasts.${i}.issuedAt`, "duplicate origin");
    seen.add(t);
    const longest = Math.max(0, ...Object.values(h.lines).map((rows) => rows.length));
    // Out of sample: a hindcast must end before the live forecast's origin (the history it is scored on).
    if (t + longest * stepMs > issued) add(`hindcasts.${i}`, "must end at or before forecast.issuedAt");
  });
  if (issues.length) return { ok: false, issues };
  return { ok: true, upload: { ...u, modelRevision: u.modelRevision ?? null } as FoundationUpload };
}
