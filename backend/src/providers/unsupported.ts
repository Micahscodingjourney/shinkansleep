import type { LineId, LineStatus } from "../types.js";
import { unknownStatus } from "../types.js";
import type { StatusProvider } from "./types.js";

export const UNSUPPORTED_LINES: readonly LineId[] = ["tokaido", "sanyo", "kyushu", "nishiKyushu"];

const OPERATOR: Partial<Record<LineId, string>> = {
  tokaido: "JR Central",
  sanyo: "JR West",
  kyushu: "JR Kyushu",
  nishiKyushu: "JR Kyushu",
};

/**
 * Lines with no public machine-readable feed yet. Always "unknown" so the app fails safe
 * (alarm rings at the normal time).
 * TODO: plug in a JR Central / JR West / JR Kyushu provider when a usable feed exists.
 */
export class UnsupportedProvider implements StatusProvider {
  readonly name = "unsupported";
  constructor(
    readonly lines: readonly LineId[] = UNSUPPORTED_LINES,
    private readonly now: () => Date = () => new Date(),
  ) {}

  async fetchStatuses(): Promise<LineStatus[]> {
    const at = this.now();
    return this.lines.map((line) =>
      unknownStatus(
        line,
        "unsupported",
        `No public live status feed from ${OPERATOR[line] ?? "the operator"} yet; your alarm will ring at the normal time.`,
        at,
      ),
    );
  }
}
