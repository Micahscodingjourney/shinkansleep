import { z } from "zod";
import { SHINKANSEN_LINES as LINES } from "../types.js";
import { CAUSES } from "./cause.js";

/** Terminal tool input: the analyst's draft. Summaries are delexicalized (slots, no digits). */
export const DisruptionAnalysisDraft = z
  .object({
    cause: z.enum(CAUSES),
    causeEvidence: z.array(z.string().max(200)).max(3),
    similarIncidentIds: z.array(z.string()).max(3),
    optionIds: z.array(z.string()).max(3),
    summaryEn: z.string().max(280),
    summaryJa: z.string().max(140),
  })
  .strict();
export type DisruptionAnalysisDraft = z.infer<typeof DisruptionAnalysisDraft>;

export const SLOTS = ["delay", "medianClearance", "p75Clearance", "resumeTime", "similarCount"] as const;
export type Slot = (typeof SLOTS)[number];

export const ToolInputs = {
  get_line_status: z.object({ line: z.enum(LINES) }).strict(),
  get_recent_notices: z.object({ line: z.enum(LINES), hours: z.number().int().min(1).max(48) }).strict(),
  search_similar_incidents: z.object({ query: z.string().min(1).max(500), line: z.enum(LINES).nullable(), cause: z.enum(CAUSES).nullable() }).strict(),
  get_clearance_stats: z.object({ line: z.enum(LINES), cause: z.enum(CAUSES) }).strict(),
  get_forecast: z.object({ line: z.enum(LINES), departureAt: z.string() }).strict(),
  list_options: z.object({ line: z.enum(LINES) }).strict(),
  submit_analysis: DisruptionAnalysisDraft,
} as const;
export type ToolName = keyof typeof ToolInputs;

const UNSUPPORTED = new Set(["minimum", "maximum", "exclusiveMinimum", "exclusiveMaximum", "multipleOf", "minLength", "maxLength", "pattern", "minItems", "maxItems", "$schema", "format"]);

/** JSON Schema for a strict tool: zod -> JSON Schema, minus keywords strict mode rejects (zod still enforces them). */
export function strictJsonSchema(schema: z.ZodType): Record<string, unknown> {
  const strip = (node: unknown): unknown => {
    if (Array.isArray(node)) return node.map(strip);
    if (node && typeof node === "object") {
      const out: Record<string, unknown> = {};
      for (const key of Object.keys(node).sort()) {
        if (UNSUPPORTED.has(key)) continue;
        out[key] = strip((node as Record<string, unknown>)[key]);
      }
      return out;
    }
    return node;
  };
  return strip(z.toJSONSchema(schema, { target: "draft-2020-12" })) as Record<string, unknown>;
}
