import { MemoryReportStore, PostgresReportStore, type ReportStore } from "../reports/store.js";
import { type KeyValueStore, MemoryKeyValueStore, PostgresKeyValueStore } from "./kv.js";
import { PostgresHistoryStore } from "./postgres.js";
import { type HistoryStore, MemoryHistoryStore } from "./store.js";

export interface HistoryStorageConfig {
  databaseUrl: string | null;
  historyFile: string | null;
}

export interface HistoryStorage {
  history: HistoryStore;
  reports: ReportStore;
  /** Derived state (model artifacts, reporter reputation): Postgres `kv_store` or memory. */
  kv: KeyValueStore;
  close(): Promise<void>;
}

/**
 * Pick storage from config, degrading instead of failing:
 *   DATABASE_URL reachable → Postgres for history and reports;
 *   otherwise HISTORY_FILE (JSONL) or plain memory, with in-memory reports.
 * Never throws: a bad database URL or unwritable file logs an error and falls back to memory.
 */
export async function openHistoryStorage(
  cfg: HistoryStorageConfig,
  logger: Pick<Console, "log" | "warn" | "error"> = console,
): Promise<HistoryStorage> {
  if (cfg.databaseUrl) {
    const pg = new PostgresHistoryStore(cfg.databaseUrl, logger);
    try {
      await pg.init();
      return { history: pg, reports: new PostgresReportStore(pg.pool), kv: new PostgresKeyValueStore(pg.pool), close: () => pg.close() };
    } catch (err) {
      logger.error(`[history] Postgres unavailable (${(err as Error)?.message ?? err}); falling back to memory. History will not survive restarts.`);
      await pg.close().catch(() => {});
    }
  }
  let mem = new MemoryHistoryStore({ file: cfg.historyFile, logger });
  try {
    await mem.init();
  } catch (err) {
    logger.error(`[history] cannot use HISTORY_FILE ${cfg.historyFile} (${(err as Error)?.message ?? err}); using memory only`);
    mem = new MemoryHistoryStore({ logger });
  }
  return { history: mem, reports: new MemoryReportStore(), kv: new MemoryKeyValueStore(), close: () => mem.close() };
}
