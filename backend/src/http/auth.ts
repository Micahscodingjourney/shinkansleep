import { createHash, timingSafeEqual } from "node:crypto";

/**
 * Constant-time check of an `Authorization: Bearer <token>` header against `expected`.
 * Both sides are hashed first so their lengths never leak.
 */
export function bearerMatches(header: string | undefined, expected: string): boolean {
  const m = /^Bearer\s+(.+)$/i.exec(header?.trim() ?? "");
  if (!m) return false;
  const a = createHash("sha256").update(m[1]!.trim()).digest();
  const b = createHash("sha256").update(expected).digest();
  return timingSafeEqual(a, b);
}

/** Best-effort client IP for rate limiting. Render sits behind Cloudflare, which sets CF-Connecting-IP. */
export function clientIp(header: (name: string) => string | undefined): string {
  const cf = header("cf-connecting-ip")?.trim();
  if (cf) return cf;
  const xff = header("x-forwarded-for")?.split(",")[0]?.trim();
  return xff || "unknown";
}

/** Reject with a value after `ms` (used to bound optional work on hot endpoints). */
export function withTimeout<T>(p: Promise<T>, ms: number): Promise<T> {
  let timer: NodeJS.Timeout | undefined;
  return Promise.race([
    p,
    new Promise<never>((_, reject) => {
      timer = setTimeout(() => reject(new Error(`timed out after ${ms} ms`)), ms);
    }),
  ]).finally(() => clearTimeout(timer));
}
