//
//  AskModelRouter.swift
//  Shinkansleep — Intelligence
//
//  Stage 2 of the Ask router (docs/AI.md 5.2). The keyword parser (stage 1, Core) handles
//  everything it is confident about; only `.openQuestion` reaches the model, which classifies
//  the utterance with guided generation into a closed `AskIntentDTO` (enums + ranged ints, so
//  the output is always a well-formed intent). The result is then evidence-checked against
//  the utterance: a mutation the user did not literally ask for is downgraded, and times or
//  lines the user did not say are dropped. 2 s timeout → the parser's answer.
//

import Foundation
import FoundationModels

@Generable
enum AskKindDTO {
    case canIMakeIt, skipNext, whyAlarmMoved, lineStatus, delayChance, setWake, openQuestion, unsupported
}

@Generable
enum AskDayDTO {
    case today, tomorrow, nextAlarm
}

@Generable
enum AskLineDTO {
    case tokaido, sanyo, kyushu, tohoku, yamagata, akita, joetsu, hokuriku, hokkaido, nishiKyushu, unspecified
}

@Generable
struct AskIntentDTO {
    @Guide(description: "What the user wants. canIMakeIt: whether they reach an event on time. skipNext: no alarm on a day. whyAlarmMoved: why the alarm time changed. lineStatus: is the line running or late now. delayChance: chance of a delay later. setWake: one-time alarm at a clock time. openQuestion: anything else about their train or alarm. unsupported: unrelated.")
    var kind: AskKindDTO
    @Guide(description: "Which day the user means; nextAlarm when they do not say.")
    var day: AskDayDTO
    @Guide(description: "Hour (0-23) the user said, or -1 if they said no time.", .range(-1...23))
    var hour: Int
    @Guide(description: "Minute (0-59) the user said, or -1 if they said no time.", .range(-1...59))
    var minute: Int
    @Guide(description: "Shinkansen line the user named, or unspecified.")
    var line: AskLineDTO
}

enum AskModelRouter {
    static let promptVersion = "ask-router-v1"

    static let instructions = """
    You classify one question from a Shinkansen commuter for an alarm app. \
    Fill every field. Only use setWake or skipNext when the user explicitly asks to change or skip an alarm. \
    Never invent a time or a line the user did not say.
    """

    /// Classifies `utterance`; nil on timeout, error or when the model is unavailable.
    static func classify(_ utterance: String, snapshot: AskSnapshot,
                         timeout: Duration = .seconds(2)) async -> (intent: AskIntent?, failure: String?) {
        do {
            let dto = try await IntelligenceRuntime.withTimeout(timeout) {
                let session = LanguageModelSession(instructions: instructions)
                let response = try await session.respond(to: utterance, generating: AskIntentDTO.self,
                                                         options: GenerationOptions(sampling: .greedy))
                return response.content
            }
            return (evidenceChecked(dto, utterance: utterance), nil)
        } catch {
            return (nil, IntelligenceRuntime.code(for: error))
        }
    }

    /// Maps the DTO to an `AskIntent`, keeping only what the utterance supports.
    static func evidenceChecked(_ dto: AskIntentDTO, utterance: String) -> AskIntent {
        let text = AskText.prepare(utterance)
        let saidTime = AskText.time(in: text)
        let saidLine = AskText.line(in: text)
        let day: AskDay = switch dto.day {
        case .today: .today
        case .tomorrow: .tomorrow
        case .nextAlarm: .nextAlarm
        }
        switch dto.kind {
        case .canIMakeIt:
            return .canIMakeIt(eventTime: saidTime.map { DateComponents(hour: $0.hour, minute: $0.minute) })
        case .skipNext:
            // Mutations need literal evidence (a skip/cancel word, no negation).
            let words = ["skip", "cancel", "turn off", "no alarm", "day off", "スキップ", "休み", "止め", "なし", "いらない", "不要"]
            guard AskText.any(text, words), !AskText.isNegated(text, verbs: "skip|cancel|turn off") else { return .openQuestion(utterance) }
            return .skipNext(day: AskText.day(in: text))
        case .setWake:
            // The time must be the one the user said, not one the model picked.
            guard let said = saidTime, said.hour == dto.hour, said.minute == max(0, dto.minute) else {
                return .openQuestion(utterance)
            }
            return .setWake(day: AskText.day(in: text) == .nextAlarm ? day : AskText.day(in: text), hour: said.hour, minute: said.minute)
        case .whyAlarmMoved:
            return .whyAlarmMoved
        case .lineStatus:
            return .lineStatus(saidLine)
        case .delayChance:
            return .delayChance(saidLine)
        case .openQuestion:
            return .openQuestion(utterance)
        case .unsupported:
            return .unsupported
        }
    }
}
