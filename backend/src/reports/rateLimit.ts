/**
 * In-memory token bucket per key (deviceId hash, client IP). One instance per process; fine for a
 * single-instance deploy. Idle buckets are evicted so memory stays bounded.
 */
export class TokenBucketLimiter {
  private readonly buckets = new Map<string, { tokens: number; at: number }>();

  constructor(
    /** Burst size. */
    private readonly capacity: number,
    /** Tokens added per second. */
    private readonly refillPerSec: number,
    private readonly now: () => number = Date.now,
    private readonly maxKeys = 50_000,
  ) {}

  /** Current (refilled) token count, without storing it. */
  private state(key: string): { tokens: number; at: number } {
    const t = this.now();
    const b = this.buckets.get(key);
    if (!b) return { tokens: this.capacity, at: t };
    const tokens = Math.min(this.capacity, b.tokens + ((t - b.at) / 1000) * this.refillPerSec);
    return { tokens, at: t };
  }

  /** Would `take` succeed? Returns seconds to wait (0 = allowed now). */
  check(key: string): number {
    const s = this.state(key);
    return s.tokens >= 1 ? 0 : Math.ceil((1 - s.tokens) / this.refillPerSec);
  }

  /** Consume one token. Returns 0 on success, else seconds to wait (nothing consumed). */
  take(key: string): number {
    const s = this.state(key);
    if (s.tokens < 1) return Math.ceil((1 - s.tokens) / this.refillPerSec);
    this.buckets.delete(key); // re-insert to keep Map order ≈ LRU
    this.buckets.set(key, { tokens: s.tokens - 1, at: s.at });
    this.evict();
    return 0;
  }

  /** Drop least-recently-used buckets beyond maxKeys (a dropped bucket behaves as full). */
  private evict(): void {
    for (const k of this.buckets.keys()) {
      if (this.buckets.size <= this.maxKeys) break;
      this.buckets.delete(k);
    }
  }
}
