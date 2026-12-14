import type { StatusProvider } from "../src/providers/types.js";
import type { LineId, LineStatus, LineStatusKind } from "../src/types.js";

export const quiet = { warn: () => {}, log: () => {} };

export function status(line: LineId, kind: LineStatusKind, delayMinutes: number | null = null, source = "test"): LineStatus {
  return { line, kind, delayMinutes, message: null, source, fetchedAt: "2026-12-14T21:50:00.000Z" };
}

export class FakeProvider implements StatusProvider {
  calls = 0;
  constructor(
    readonly name: string,
    readonly lines: readonly LineId[],
    public impl: () => Promise<LineStatus[]> | LineStatus[],
  ) {}
  async fetchStatuses(): Promise<LineStatus[]> {
    this.calls++;
    return this.impl();
  }
}
