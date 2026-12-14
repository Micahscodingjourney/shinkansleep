import type { LineId, LineStatusKind } from "../types.js";

export interface PushPayload {
  aps: { "content-available": 1 };
  shinkansleep: { line: LineId; kind: LineStatusKind; delayMinutes: number | null };
}

export interface PushResult {
  ok: boolean;
  status?: number;
  reason?: string;
  /** Token is invalid/unregistered; caller should drop the device. */
  unregistered?: boolean;
}

export interface Pusher {
  readonly name: string;
  send(deviceToken: string, payload: PushPayload): Promise<PushResult>;
  close?(): void;
}

export function silentPayload(line: LineId, kind: LineStatusKind, delayMinutes: number | null): PushPayload {
  return { aps: { "content-available": 1 }, shinkansleep: { line, kind, delayMinutes } };
}
