//
//  LateNotePolisher.swift
//  Shinkansleep — Features/Certificate
//
//  Optional on-device rewording of the "I'm late" message (docs/WAVE1.md §7 G). Same pattern
//  as the morning briefing (docs/AI.md 4): the model sees only the slot template, never the
//  numbers; its sentences go through `LateNoteTemplate.validatePolish` (same slots, no raw
//  numbers, number/entity/claim grounding, language, length). Anything else, a timeout or an
//  unavailable model → nil, and the caller keeps the deterministic template.
//

import Foundation
import FoundationModels

@Generable
struct LateNoteDraft {
    @Guide(description: "The same message reworded in two or three short, polite sentences. Keep every {slot} exactly as written and use each one. Never write digits.",
           .maximumCount(3))
    var sentences: [String]
}

struct LateNotePolisher: Sendable {
    /// The reworded message, or nil (unavailable, timeout, or failed checks).
    func polish(_ note: LateNote, timeout: Duration = .seconds(4)) async -> String? {
        let japanese = note.facts.isJapanese
        let locale = Locale(identifier: japanese ? "ja_JP" : "en_US")
        let available = await MainActor.run { IntelligenceAvailability.shared.isAvailable(for: locale) }
        guard available else { return nil }
        let instructions = LateNoteTemplate.polishInstructions(japanese: japanese)
        let prompt = LateNoteTemplate.polishPrompt(note)
        do {
            let sentences = try await IntelligenceRuntime.withTimeout(timeout) {
                let session = LanguageModelSession(instructions: instructions)
                let response = try await session.respond(to: prompt, generating: LateNoteDraft.self,
                                                         options: GenerationOptions(temperature: 0.6))
                return response.content.sentences
            }
            return LateNoteTemplate.validatePolish(sentences, note: note)
        } catch {
            return nil
        }
    }
}
