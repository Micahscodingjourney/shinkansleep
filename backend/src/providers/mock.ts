import { z } from "zod";
import { KINDS, LINES, type LineId, type LineStatus } from "../types.js";
import type { StatusProvider } from "./types.js";

const entry = z.object({
  kind: z.enum(KINDS),
  delayMinutes: z.number().int().min(0).nullable().optional(),
  message: z.string().nullable().optional(),
});
/**
 * MOCK_STATUS accepts either an object keyed by line:
 *   {"tohoku":{"kind":"delayed","delayMinutes":25,"message":"Snow"}}
 * or an array: [{"line":"tohoku","kind":"delayed","delayMinutes":25}]
 */
const mockSchema = z.union([
  z.partialRecord(z.enum(LINES), entry),
  z.array(entry.extend({ line: z.enum(LINES) })),
]);

export class MockProvider implements StatusProvider {
  readonly name = "mock";
  readonly authoritative = true;
  readonly lines: readonly LineId[];
  private readonly entries: Array<z.infer<typeof entry> & { line: LineId }>;

  constructor(json: string, private readonly now: () => Date = () => new Date()) {
    const parsed = mockSchema.parse(JSON.parse(json));
    this.entries = Array.isArray(parsed)
      ? parsed
      : (Object.entries(parsed) as Array<[LineId, z.infer<typeof entry>]>).map(([line, e]) => ({ ...e, line }));
    this.lines = this.entries.map((e) => e.line);
  }

  async fetchStatuses(): Promise<LineStatus[]> {
    const at = this.now().toISOString();
    return this.entries.map((e) => ({
      line: e.line,
      kind: e.kind,
      delayMinutes: e.delayMinutes ?? null,
      message: e.message ?? null,
      source: "mock",
      fetchedAt: at,
    }));
  }
}
