//
//  IntelligenceForecast.swift
//  Shinkansleep — Core
//
//  Wire format of the backend's `GET /v1/forecast` (docs/AI.md 3.6) and its mapping to Core's
//  `DelayPrediction` (AI.md calls it `DelayForecast`; Core's advisory type is used on device).
//  Pure Foundation: compiled and tested on Linux.
//

import Foundation

struct DelayForecastWire: Codable, Sendable, Equatable {
    struct Threshold: Codable, Sendable, Equatable {
        var minutes: Int
        var p: Double
        var interval: [Double]
        var observable: Bool
    }
    struct Driver: Codable, Sendable, Equatable {
        var feature: String
        var direction: String
        var text: String
        var textJa: String
    }
    var line: String
    var departureAt: String
    var generatedAt: String
    var horizonMinutes: Int
    var thresholds: [Threshold]
    var drivers: [Driver]
    var source: String
    var modelVersion: String

    /// Prefers the 15-minute threshold (the size that moves alarms), else the smallest observable.
    /// Confidence = 1 − Venn-Abers interval width, halved for the population prior.
    func prediction(japanese: Bool) -> DelayPrediction? {
        let usable = thresholds.filter(\.observable)
        guard let pick = usable.first(where: { $0.minutes == 15 }) ?? usable.min(by: { $0.minutes < $1.minutes }) else {
            return nil
        }
        let width = pick.interval.count == 2 ? max(0, pick.interval[1] - pick.interval[0]) : 0.5
        var confidence = min(1, max(0, 1 - width))
        if source == "prior" { confidence *= 0.5 }
        let driver = drivers.first.map { japanese ? $0.textJa : $0.text }
        return DelayPrediction(probability: min(1, max(0, pick.p)), thresholdMinutes: pick.minutes,
                               confidence: confidence, rationale: driver)
    }
}
