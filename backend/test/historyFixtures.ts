import type {
  LineObservation,
  NoticeObservation,
  TrainObservation,
  WeatherObservation,
} from "../src/history/types.js";
import type { LineId } from "../src/types.js";

export const T0 = Date.parse("2026-12-15T06:00:00.000Z");
export const at = (min: number) => new Date(T0 + min * 60_000).toISOString();

export function lineObs(min: number, line: LineId, kind: LineObservation["kind"] = "normal", delay: number | null = null): LineObservation {
  return { observedAt: at(min), line, kind, delayMinutes: delay, source: "test", message: `${kind} msg`, fetchedAt: at(min), reason: "change" };
}

export function trainObs(min: number, line: LineId, number: string, delay: number): TrainObservation {
  return {
    observedAt: at(min), serviceDate: "2026-12-15", line, operator: "jrcentral", trainType: "6", trainName: "Nozomi",
    trainNumber: number, direction: "down", delayMinutes: delay, stationId: "10", stationName: "Nagoya", position: "at", reason: "change",
  };
}

export function weatherObs(min: number, location: string, lines: LineId[], missing = false): WeatherObservation {
  return {
    observedAt: at(min), location, latitude: 35.1, longitude: 136.9, lines, weatherTime: missing ? null : at(min),
    temperatureC: missing ? null : 1.5, precipitationMm: missing ? null : 0.2, snowfallCm: missing ? null : 0.1,
    windSpeedKmh: missing ? null : 12, windGustsKmh: missing ? null : 30.5, weatherCode: missing ? null : 71, missing, reason: "change",
  };
}

export function noticeObs(min: number, line: LineId, message: string): NoticeObservation {
  return { observedAt: at(min), line, source: "test", kind: "delayed", delayMinutes: 20, message };
}
