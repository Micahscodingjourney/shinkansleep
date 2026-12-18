//
//  BoardScanService.swift
//  Shinkansleep — Intelligence
//
//  Wave 3 (camera), docs/WAVE3.md §3: board photo → OCR → `BoardTextParser` → "your train"
//  (`BoardMatcher`) → optional on-device model fill of that row's low-confidence fields →
//  evidence-checked fusion (`BoardFieldFusion`).
//
//  Same pattern as ticket scan (docs/AI.md §6): the model gets a schema built at run time
//  (`DynamicGenerationSchema`) whose fields can only take values that literally occur in the
//  OCR text, or "unknown", so it chooses between readings instead of writing text; its choices
//  are re-checked against the text and confident parser fields always win. The model is only
//  asked when a field is weak and Apple Intelligence is on and available. Nothing here can
//  change an alarm.
//

import Foundation
import FoundationModels
import UIKit

enum BoardLLMFiller {
    /// Builds the constrained schema from the candidates.
    static func schema(for candidates: BoardCandidates) throws -> GenerationSchema {
        let unknown = BoardLLMPrompt.unknown
        func choice(_ name: String, _ values: [String]) -> DynamicGenerationSchema {
            DynamicGenerationSchema(name: name, anyOf: Array(Set(values)).sorted() + [unknown])
        }
        let root = DynamicGenerationSchema(
            name: "BoardRow",
            description: "Fields of one row of a railway departure board",
            properties: [
                .init(name: "service", description: "Train type or service name (のぞみ, 快速, Local)",
                      schema: choice("Service", candidates.services)),
                .init(name: "trainNumber", description: "Train number after the service name (the number before 号)",
                      schema: choice("TrainNumber", candidates.trainNumbers.map(String.init))),
                .init(name: "destination", description: "Destination station (行先, 行, for)",
                      schema: choice("Destination", candidates.stations)),
                .init(name: "platform", description: "Platform or track number (番線, のりば, Track)",
                      schema: choice("Platform", candidates.platforms.map(String.init))),
                .init(name: "time", description: "Scheduled departure time H:MM",
                      schema: choice("Time", candidates.times)),
                .init(name: "delayMinutes", description: "Minutes late (遅れ), only when the row says the train is late",
                      schema: choice("Delay", candidates.delays.map(String.init))),
            ])
        return try GenerationSchema(root: root, dependencies: [])
    }

    static func fill(row: String, context: [String], candidates: BoardCandidates,
                     timeout: Duration = .seconds(3)) async throws -> BoardLLMFields {
        let schema = try schema(for: candidates)
        let prompt = BoardLLMPrompt.prompt(row: row, context: context)
        let content = try await IntelligenceRuntime.withTimeout(timeout) {
            let session = LanguageModelSession(instructions: BoardLLMPrompt.instructions)
            let response = try await session.respond(to: prompt, schema: schema,
                                                     options: GenerationOptions(sampling: .greedy))
            return response.content
        }
        func field(_ name: String) -> String? {
            guard let value = try? content.value(String.self, forProperty: name),
                  value != BoardLLMPrompt.unknown, !value.isEmpty else { return nil }
            return value
        }
        return BoardLLMFields(service: field("service"), trainNumber: field("trainNumber").flatMap { Int($0) },
                              destination: field("destination"), platform: field("platform").flatMap { Int($0) },
                              time: field("time"), delayMinutes: field("delayMinutes").flatMap { Int($0) })
    }
}

struct BoardScanResult: Sendable {
    var reading: BoardReading
    /// The row chosen as "your train" for the plan used while scanning.
    var match: BoardMatch?
    var usedModel: Bool
    /// "documents" or "text".
    var engine: String
    /// Why the model was not used ("policy", "unavailable", "noMatch", an error code), nil when it was.
    var failure: String?
}

@MainActor
enum BoardScanService {
    /// The whole pipeline for one photo. Throws only when no text is found; the model step
    /// always falls back to the parser.
    static func scan(_ image: UIImage, plan: TrainPlan?, modelEnabled: Bool, now: Date = Date()) async throws -> BoardScanResult {
        let ocr = try await BoardOCR.recognize(image)
        return await interpret(lines: ocr.lines, engine: ocr.engine, plan: plan, modelEnabled: modelEnabled, now: now)
    }

    /// OCR lines → reading with the matched row filled where the text supports it.
    static func interpret(lines: [BoardOCRLine], engine: String, plan: TrainPlan?, modelEnabled: Bool,
                          now: Date) async -> BoardScanResult {
        var reading = BoardTextParser.parse(lines: lines, context: .from(plan: plan))
        guard let match = BoardMatcher.yourTrain(in: reading, plan: plan, now: now, calendar: .current) else {
            return BoardScanResult(reading: reading, match: nil, usedModel: false, engine: engine, failure: "noMatch")
        }
        let row = reading.rows[match.rowIndex]
        guard !row.weakFields.isEmpty else {
            return BoardScanResult(reading: reading, match: match, usedModel: false, engine: engine, failure: "policy")
        }
        let candidates = BoardCandidates.extract(row.text)
        let locale = Locale(identifier: reading.isJapanese ? "ja_JP" : "en_US")
        guard modelEnabled, !candidates.isEmpty, IntelligenceAvailability.shared.isAvailable(for: locale) else {
            return BoardScanResult(reading: reading, match: match, usedModel: false, engine: engine, failure: "unavailable")
        }
        do {
            let fields = try await BoardLLMFiller.fill(row: row.text, context: reading.rowTexts, candidates: candidates)
            reading.rows[match.rowIndex] = BoardFieldFusion.merge(row: row, llm: fields, context: .from(plan: plan))
            return BoardScanResult(reading: reading, match: match, usedModel: true, engine: engine, failure: nil)
        } catch {
            return BoardScanResult(reading: reading, match: match, usedModel: false, engine: engine,
                                   failure: IntelligenceRuntime.code(for: error))
        }
    }
}
