//
//  BriefingGenerator.swift
//  Shinkansleep — Intelligence
//
//  Morning briefing generation (docs/AI.md 4): guided generation of a delexicalized
//  `BriefingDraft` (slots, no digits), then Core's `BriefingValidator` (raw-number check,
//  slot filling, number/entity/claim grounding, length). Any failure, the 2.5 s timeout, a
//  safety reason or an unavailable model → the deterministic `BriefingTemplate`.
//

import Foundation
import FoundationModels

@Generable
struct BriefingDraft {
    @Guide(description: "Two or three short spoken sentences. Use {slots} for every time, number, line or train name. Never write digits.",
           .maximumCount(3))
    var sentences: [String]
}

struct BriefingResult: Sendable {
    var text: String
    var usedModel: Bool
    var failure: String?
    var latency: Duration
    var modelVariant: String?
}

struct BriefingGenerator: Sendable {
    static let promptVersion = BriefingPrompt.version

    func generate(facts: FactSheet, style: BriefingStyle, timeout: Duration = .milliseconds(2500)) async -> BriefingResult {
        let start = ContinuousClock.now
        let template = BriefingTemplate.render(facts, style: style)
        func fallback(_ failure: String) -> BriefingResult {
            BriefingResult(text: template, usedModel: false, failure: failure, latency: ContinuousClock.now - start, modelVariant: nil)
        }
        guard BriefingPolicy.modelAllowed(for: facts) else { return fallback("policy") }
        let locale = Locale(identifier: facts.isJapanese ? "ja_JP" : "en_US")
        let available = await MainActor.run { IntelligenceAvailability.shared.isAvailable(for: locale) }
        guard available else { return fallback("unavailable") }

        let instructions = BriefingPrompt.instructions(style: style, japanese: facts.isJapanese)
        let prompt = BriefingPrompt.prompt(facts: facts)
        do {
            let sentences = try await IntelligenceRuntime.withTimeout(timeout) {
                let session = LanguageModelSession(instructions: instructions)
                let response = try await session.respond(to: prompt, generating: BriefingDraft.self,
                                                         options: GenerationOptions(temperature: 0.5))
                return response.content.sentences
            }
            switch BriefingValidator.validate(sentenceTemplates: sentences, facts: facts,
                                              maxCharacters: BriefingPolicy.maxCharacters(for: facts)) {
            case .success(let text):
                return BriefingResult(text: text, usedModel: true, failure: nil, latency: ContinuousClock.now - start,
                                      modelVariant: IntelligenceAvailability.modelVariantDescription)
            case .failure(let failure):
                var result = fallback(failure.code)
                result.modelVariant = IntelligenceAvailability.modelVariantDescription
                return result
            }
        } catch {
            return fallback(IntelligenceRuntime.code(for: error))
        }
    }

    /// Warms the model when the briefing UI is about to be used.
    static func prewarm() {
        guard case .available = SystemLanguageModel.default.availability else { return }
        LanguageModelSession(instructions: BriefingPrompt.instructions(style: .calm, japanese: false)).prewarm()
    }
}
