import type { ApnsConfig } from "./push/apns.js";

export interface Config {
  port: number;
  odptConsumerKey: string | null;
  mockStatus: string | null;
  /** Comma list of providers to disable, e.g. "jreast" (handy offline). */
  disabledProviders: Set<string>;
  apns: ApnsConfig | null;
  pushIntervalMs: number;
  /** Contact address shown on the /privacy and /support pages. */
  supportEmail: string | null;
  /** Postgres connection string for durable history + crowd reports. Null → memory/file. */
  databaseUrl: string | null;
  /** History recorder pass interval (default 5 min, min 60 s). */
  historyIntervalMs: number;
  /** Re-store unchanged line rows only after this long; 0 (default) stores all 49 lines every pass. */
  historyLineHeartbeatMs: number;
  /** JSONL file for the history when no database is configured. Null → memory only. */
  historyFile: string | null;
  /** Bearer token for GET /v1/history/export. Null → endpoint answers 404. */
  historyExportToken: string | null;
  /** Bearer token for /v1/cron/tick. Null → endpoint answers 404. */
  cronToken: string | null;
  /** Bearer token for /v1/admin/* (retrain, model status). Null → those endpoints answer 404. */
  adminToken: string | null;
  /** Enables the Claude disruption analyst. Null → rule-based analyst only. */
  anthropicApiKey: string | null;
  /** Claude model for the analyst (default claude-opus-5-5). */
  anthropicModel: string;
  /** Claude analyses per hour across all lines (default 30). */
  aiMaxCallsPerHour: number;
  /** Days of history the nightly retrain uses (default 120). */
  mlTrainDays: number;
}

/** Shared secrets shorter than this are refused: they could be guessed. `openssl rand -hex 32` gives 64. */
export const MIN_TOKEN_LENGTH = 32;

function secretToken(env: NodeJS.ProcessEnv, name: string, warn: (msg: string) => void): string | null {
  const v = env[name]?.trim();
  if (!v) return null;
  if (v.length < MIN_TOKEN_LENGTH) {
    warn(`[config] ${name} is shorter than ${MIN_TOKEN_LENGTH} characters, so its endpoints stay off. Generate one with: openssl rand -hex 32`);
    return null;
  }
  return v;
}

export function loadConfig(env: NodeJS.ProcessEnv = process.env, warn: (msg: string) => void = console.warn): Config {
  const { APNS_KEY_ID, APNS_TEAM_ID, APNS_KEY_P8, APNS_BUNDLE_ID, APNS_ENV } = env;
  const apns: ApnsConfig | null =
    APNS_KEY_ID && APNS_TEAM_ID && APNS_KEY_P8
      ? {
          keyId: APNS_KEY_ID,
          teamId: APNS_TEAM_ID,
          keyP8: APNS_KEY_P8,
          bundleId: APNS_BUNDLE_ID || "com.shinkansleep.app",
          env: APNS_ENV === "production" ? "production" : "sandbox",
        }
      : null;
  return {
    port: Number(env.PORT) || 8787,
    odptConsumerKey: env.ODPT_CONSUMER_KEY?.trim() || null,
    mockStatus: env.MOCK_STATUS?.trim() || null,
    disabledProviders: new Set((env.DISABLE_PROVIDERS ?? "").split(",").map((s) => s.trim()).filter(Boolean)),
    apns,
    supportEmail: env.SUPPORT_EMAIL?.trim() || null,
    pushIntervalMs: Math.max(30_000, Number(env.PUSH_INTERVAL_MS) || 60_000),
    databaseUrl: env.DATABASE_URL?.trim() || null,
    historyIntervalMs: Math.max(60_000, Number(env.HISTORY_INTERVAL_MS) || 5 * 60_000),
    historyLineHeartbeatMs: Math.max(0, Number(env.HISTORY_LINE_HEARTBEAT_MS) || 0),
    historyFile: env.HISTORY_FILE?.trim() || null,
    historyExportToken: secretToken(env, "HISTORY_EXPORT_TOKEN", warn),
    cronToken: secretToken(env, "CRON_TOKEN", warn),
    adminToken: secretToken(env, "ADMIN_TOKEN", warn),
    anthropicApiKey: env.ANTHROPIC_API_KEY?.trim() || null,
    anthropicModel: env.ANTHROPIC_MODEL?.trim() || "claude-opus-5-5",
    aiMaxCallsPerHour: Math.max(0, Number.isFinite(Number(env.AI_MAX_CALLS_PER_HOUR)) && env.AI_MAX_CALLS_PER_HOUR ? Number(env.AI_MAX_CALLS_PER_HOUR) : 30),
    mlTrainDays: Math.min(366, Math.max(14, Number(env.ML_TRAIN_DAYS) || 120)),
  };
}
