import { HeartbeatThinner, type LineObservation, type NoticeObservation } from "../history/types.js";
import type { HistoryReader } from "../ml/types.js";
import type { LineId } from "../types.js";
import { type CauseCategory, classifyCause } from "./cause.js";
import { extractPlace } from "./places.js";

export type { CauseCategory } from "./cause.js";

export interface Incident {
  id: string;
  line: LineId;
  start: string;
  /** null = ongoing or right-censored (logging gap / end of data). */
  end: string | null;
  maxDelayMinutes: number | null;
  suspended: boolean;
  cause: CauseCategory;
  /** e.g. "Odawara", from the text. */
  place: string | null;
  /** Distinct operator texts, ja and en. */
  texts: string[];
  /** Last time the incident was observed (for censored durations). */
  lastSeen: string;
  /** true when the end was not observed (recorder gap or still ongoing). */
  censored: boolean;
}

/** An incident ends after this much continuous `normal`. */
export const INCIDENT_END_NORMAL_MIN = 20;
/** Rows further apart than this mean the recorder was down: the incident is right-censored. */
export const INCIDENT_MAX_GAP_MIN = 75;

const isLineObs = (r: LineObservation | NoticeObservation): r is LineObservation => "fetchedAt" in r;
const disrupted = (k: string) => k === "delayed" || k === "suspended";

/** Duration in minutes (to the end, or to the last sighting when censored). */
export function incidentDurationMin(i: Incident): number {
  return Math.max(0, (Date.parse(i.end ?? i.lastSeen) - Date.parse(i.start)) / 60_000);
}

/**
 * Group line observations into incidents: one starts when the line leaves normal (delayed/suspended) and
 * ends after 20 min of normal. Logging gaps and the end of the data right-censor an open incident.
 * Notices observed during an incident add their texts.
 */
export async function buildIncidents(obs: AsyncIterable<LineObservation | NoticeObservation> | Iterable<LineObservation | NoticeObservation>, opts: { until?: Date } = {}): Promise<Incident[]> {
  const lines = new Map<LineId, LineObservation[]>();
  const notices = new Map<LineId, NoticeObservation[]>();
  for await (const r of obs as AsyncIterable<LineObservation | NoticeObservation>) {
    // All 49 lines (wave 1 lifted the Shinkansen-only filter: commuter lines get the analyst and clearance).
    const m = isLineObs(r) ? lines : notices;
    const list = (m as Map<LineId, (LineObservation | NoticeObservation)[]>).get(r.line) ?? [];
    list.push(r);
    (m as Map<LineId, (LineObservation | NoticeObservation)[]>).set(r.line, list);
  }
  const out: Incident[] = [];
  const until = opts.until?.getTime() ?? Infinity;
  for (const [line, rowsRaw] of lines) {
    const rows = [...rowsRaw].sort((a, b) => Date.parse(a.observedAt) - Date.parse(b.observedAt));
    let cur: { start: number; last: number; endCandidate: number | null; maxDelay: number | null; suspended: boolean; texts: Set<string> } | null = null;
    const close = (end: number | null, censored: boolean) => {
      if (!cur) return;
      out.push({
        id: `${line}-${new Date(cur.start).toISOString().replace(/[-:]/g, "").slice(0, 13)}`,
        line,
        start: new Date(cur.start).toISOString(),
        end: end === null ? null : new Date(end).toISOString(),
        maxDelayMinutes: cur.maxDelay,
        suspended: cur.suspended,
        cause: "other",
        place: null,
        texts: [...cur.texts],
        lastSeen: new Date(cur.endCandidate ?? cur.last).toISOString(),
        censored,
      });
      cur = null;
    };
    let prevT: number | null = null;
    for (const r of rows) {
      const t = Date.parse(r.observedAt);
      if (cur && prevT !== null && t - prevT > INCIDENT_MAX_GAP_MIN * 60_000) {
        if (cur.endCandidate !== null) close(cur.endCandidate, false);
        else close(null, true);
      }
      prevT = t;
      if (r.kind === "unknown") {
        if (cur) close(cur.endCandidate, cur.endCandidate === null);
        continue;
      }
      if (disrupted(r.kind)) {
        if (cur && cur.endCandidate !== null && t - cur.endCandidate >= INCIDENT_END_NORMAL_MIN * 60_000) close(cur.endCandidate, false);
        if (!cur) cur = { start: t, last: t, endCandidate: null, maxDelay: null, suspended: false, texts: new Set() };
        cur.last = t;
        cur.endCandidate = null;
        if (r.delayMinutes !== null) cur.maxDelay = Math.max(cur.maxDelay ?? 0, r.delayMinutes);
        if (r.kind === "suspended") cur.suspended = true;
        if (r.message) cur.texts.add(r.message);
      } else if (cur) {
        if (cur.endCandidate === null) cur.endCandidate = t;
        else if (t - cur.endCandidate >= INCIDENT_END_NORMAL_MIN * 60_000) close(cur.endCandidate, false);
      }
    }
    if (cur) {
      const c = cur as { endCandidate: number | null };
      const lastT = prevT ?? 0;
      if (c.endCandidate !== null && Math.min(until, lastT + INCIDENT_MAX_GAP_MIN * 60_000) - c.endCandidate >= INCIDENT_END_NORMAL_MIN * 60_000) close(c.endCandidate, false);
      else close(null, true);
    }
  }
  // Attach notice texts and classify.
  for (const inc of out) {
    const s = Date.parse(inc.start);
    const e = Date.parse(inc.end ?? inc.lastSeen) + 5 * 60_000;
    for (const n of notices.get(inc.line) ?? []) {
      const t = Date.parse(n.observedAt);
      if (t >= s - 5 * 60_000 && t <= e && !inc.texts.includes(n.message)) inc.texts.push(n.message);
    }
    const all = inc.texts.join("\n");
    inc.cause = classifyCause(all).cause;
    inc.place = extractPlace(all, inc.line);
  }
  return out.sort((a, b) => Date.parse(a.start) - Date.parse(b.start));
}

/** Incidents from the history store over a range (lines + notices only). */
export async function incidentsFromHistory(history: HistoryReader, from: Date, to: Date): Promise<Incident[]> {
  // A year of every-pass rows would not fit in memory: keep changes plus one unchanged row per hour and line.
  const thin = new HeartbeatThinner(60 * 60_000);
  async function* rows(): AsyncGenerator<LineObservation | NoticeObservation> {
    for await (const rec of history.iterate({ from, to }, { types: ["line", "notice"] })) {
      if (rec.type === "line" && thin.keep(rec.row)) yield rec.row;
      else if (rec.type === "notice") yield rec.row;
    }
  }
  return buildIncidents(rows(), { until: to });
}
