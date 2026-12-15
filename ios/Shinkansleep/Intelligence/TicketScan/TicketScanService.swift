//
//  TicketScanService.swift
//  Shinkansleep — Intelligence
//
//  Ticket scan pipeline (docs/AI.md 6): OCR → Core's rule parser → candidate extraction →
//  constrained extraction by the on-device model → evidence-checked fusion → review sheet.
//
//  The model is given a schema built at run time (`DynamicGenerationSchema`) whose fields can
//  only take values that literally occur in the OCR text (the candidates) or "unknown", so it
//  chooses between readings instead of writing free text. Its choices are then re-checked by
//  `TicketFieldFusion` (a value must be supported by the text; confident parser fields always
//  win), and the user confirms every field before anything is saved.
//

import Foundation
import FoundationModels
import UIKit

enum TicketLLMExtractor {
    /// Builds the constrained schema from the candidates.
    static func schema(for candidates: TicketCandidates) throws -> GenerationSchema {
        let unknown = TicketLLMPrompt.unknown
        func choice(_ name: String, _ values: [String]) -> DynamicGenerationSchema {
            DynamicGenerationSchema(name: name, anyOf: Array(Set(values)).sorted() + [unknown])
        }
        let stations = candidates.stations
        let root = DynamicGenerationSchema(
            name: "Ticket",
            description: "Fields of one Shinkansen ticket",
            properties: [
                .init(name: "trainName", description: "Train service name", schema: choice("TrainName", candidates.trainNames)),
                .init(name: "trainNumber", description: "Train number (the number before 号)",
                      schema: choice("TrainNumber", candidates.trainNumbers.map(String.init))),
                .init(name: "from", description: "Departure station (発)", schema: choice("FromStation", stations)),
                .init(name: "to", description: "Arrival station (着)", schema: choice("ToStation", stations)),
                .init(name: "departure", description: "Departure time H:MM", schema: choice("DepartureTime", candidates.times)),
            ])
        return try GenerationSchema(root: root, dependencies: [])
    }

    static func extract(lines: [String], candidates: TicketCandidates,
                        timeout: Duration = .seconds(3)) async throws -> TicketLLMFields {
        let schema = try schema(for: candidates)
        let prompt = TicketLLMPrompt.prompt(lines: lines)
        let content = try await IntelligenceRuntime.withTimeout(timeout) {
            let session = LanguageModelSession(instructions: TicketLLMPrompt.instructions)
            let response = try await session.respond(to: prompt, schema: schema,
                                                     options: GenerationOptions(sampling: .greedy))
            return response.content
        }
        func field(_ name: String) -> String? {
            guard let value = try? content.value(String.self, forProperty: name),
                  value != TicketLLMPrompt.unknown, !value.isEmpty else { return nil }
            return value
        }
        return TicketLLMFields(trainName: field("trainName"), trainNumber: field("trainNumber").flatMap { Int($0) },
                               from: field("from"), to: field("to"), date: nil, departure: field("departure"))
    }
}

struct TicketScanResult: Sendable {
    var draft: TicketDraft
    var lines: [String]
    var usedModel: Bool
    var failure: String?
}

@MainActor
enum TicketScanService {
    /// The whole pipeline for one image. Never throws past OCR: the model step falls back to
    /// the parser's draft.
    static func scan(_ image: UIImage, store: IntelligenceStore) async throws -> TicketScanResult {
        let start = ContinuousClock.now
        let lines = try await TicketOCR.recognize(image)
        let result = await interpret(lines: lines, modelEnabled: store.smartFeaturesEnabled)
        store.log(IntelligenceEvalRecord(at: Date(), feature: .ticket, promptVersion: TicketLLMPrompt.version,
                                         modelVariant: result.usedModel ? IntelligenceAvailability.modelVariantDescription : "rules",
                                         latencyMilliseconds: IntelligenceRuntime.milliseconds(since: start),
                                         usedModel: result.usedModel, verdict: result.failure ?? "ok"))
        return result
    }

    /// OCR lines → fused draft (also used by the on-device eval harness).
    static func interpret(lines: [String], modelEnabled: Bool) async -> TicketScanResult {
        let parsed = TicketTextParser.parse(lines: lines)
        let candidates = TicketCandidates.extract(lines)
        // The parser already has every required field with confidence: no model needed.
        guard parsed.needsReview.isEmpty == false || parsed.line == nil else {
            return TicketScanResult(draft: TicketFieldFusion.merge(parsed: parsed, llm: nil, ocrText: lines),
                                    lines: lines, usedModel: false, failure: "policy")
        }
        let japanese = lines.contains { GroundingText.containsJapanese($0) }
        let locale = Locale(identifier: japanese ? "ja_JP" : "en_US")
        guard modelEnabled, !candidates.isEmpty, IntelligenceAvailability.shared.isAvailable(for: locale) else {
            return TicketScanResult(draft: TicketFieldFusion.merge(parsed: parsed, llm: nil, ocrText: lines),
                                    lines: lines, usedModel: false, failure: "unavailable")
        }
        do {
            let fields = try await TicketLLMExtractor.extract(lines: lines, candidates: candidates)
            return TicketScanResult(draft: TicketFieldFusion.merge(parsed: parsed, llm: fields, ocrText: lines),
                                    lines: lines, usedModel: true, failure: nil)
        } catch {
            return TicketScanResult(draft: TicketFieldFusion.merge(parsed: parsed, llm: nil, ocrText: lines),
                                    lines: lines, usedModel: false, failure: IntelligenceRuntime.code(for: error))
        }
    }
}
