import type pg from "pg";

/**
 * Small JSON key-value store for derived state (model artifacts, reporter reputation). Lives in the same
 * database as the history (table `kv_store`, migration 2); memory when there is no database.
 */
export interface KeyValueStore {
  readonly kind: string;
  get<T = unknown>(key: string): Promise<T | null>;
  put(key: string, value: unknown): Promise<void>;
}

export class MemoryKeyValueStore implements KeyValueStore {
  readonly kind = "memory";
  private readonly map = new Map<string, string>();
  async get<T>(key: string): Promise<T | null> {
    const v = this.map.get(key);
    return v === undefined ? null : (JSON.parse(v) as T);
  }
  async put(key: string, value: unknown): Promise<void> {
    this.map.set(key, JSON.stringify(value));
  }
}

export class PostgresKeyValueStore implements KeyValueStore {
  readonly kind = "postgres";
  constructor(private readonly pool: Pick<pg.Pool, "query">) {}
  async get<T>(key: string): Promise<T | null> {
    const res = await this.pool.query("SELECT value FROM kv_store WHERE key = $1", [key]);
    const row = res.rows[0] as { value: unknown } | undefined;
    if (!row) return null;
    return (typeof row.value === "string" ? JSON.parse(row.value) : row.value) as T;
  }
  async put(key: string, value: unknown): Promise<void> {
    await this.pool.query(
      "INSERT INTO kv_store (key, value, updated_at) VALUES ($1, $2::jsonb, now()) ON CONFLICT (key) DO UPDATE SET value = EXCLUDED.value, updated_at = now()",
      [key, JSON.stringify(value)],
    );
  }
}
