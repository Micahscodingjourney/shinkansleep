//
//  IntelligenceEvalLog.swift
//  Shinkansleep — Core
//
//  Every on-device model output is logged with its prompt version, model variant, latency
//  and validator verdict (docs/AI.md 1.6 and 10). The log stays on the device; failures can
//  be exported from the hidden Settings screen to grow the golden sets.
//

import Foundation

struct IntelligenceEvalRecord: Codable, Sendable, Equatable, Identifiable {
    enum Feature: String, Codable, Sendable { case briefing, askRouter, askAgent, ticket }

    var id: UUID
    var at: Date
    var feature: Feature
    var promptVersion: String
    var modelVariant: String
    var latencyMilliseconds: Int
    /// True when the model's output was used (it passed every check).
    var usedModel: Bool
    /// Validator verdict or failure code ("ok", "rawNumber", "timeout", "unavailable", ...).
    var verdict: String
    /// Tool calls, in order (Ask agent only).
    var toolTrace: [String]

    init(id: UUID = UUID(), at: Date, feature: Feature, promptVersion: String, modelVariant: String,
         latencyMilliseconds: Int, usedModel: Bool, verdict: String, toolTrace: [String] = []) {
        self.id = id
        self.at = at
        self.feature = feature
        self.promptVersion = promptVersion
        self.modelVariant = modelVariant
        self.latencyMilliseconds = latencyMilliseconds
        self.usedModel = usedModel
        self.verdict = verdict
        self.toolTrace = toolTrace
    }
}

/// A bounded log (newest last) with simple aggregate metrics.
struct IntelligenceEvalLog: Codable, Sendable, Equatable {
    static let capacity = 200
    private(set) var records: [IntelligenceEvalRecord] = []

    mutating func append(_ record: IntelligenceEvalRecord) {
        records.append(record)
        if records.count > Self.capacity { records.removeFirst(records.count - Self.capacity) }
    }

    /// Share of model outputs that passed validation, per feature.
    func passRate(_ feature: IntelligenceEvalRecord.Feature) -> Double? {
        let attempts = records.filter { $0.feature == feature && $0.verdict != "unavailable" && $0.verdict != "policy" }
        guard !attempts.isEmpty else { return nil }
        return Double(attempts.filter(\.usedModel).count) / Double(attempts.count)
    }

    /// 95th-percentile latency in milliseconds (nearest rank), per feature.
    func p95Latency(_ feature: IntelligenceEvalRecord.Feature) -> Int? {
        let latencies = records.filter { $0.feature == feature }.map(\.latencyMilliseconds).sorted()
        guard !latencies.isEmpty else { return nil }
        let rank = Int((0.95 * Double(latencies.count)).rounded(.up)) - 1
        return latencies[min(latencies.count - 1, max(0, rank))]
    }

    /// Failures as pretty JSON for export.
    func failuresJSON() -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let failures = records.filter { !$0.usedModel }
        guard let data = try? encoder.encode(failures) else { return "[]" }
        return String(decoding: data, as: UTF8.self)
    }
}
