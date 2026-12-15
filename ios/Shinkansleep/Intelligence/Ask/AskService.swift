//
//  AskService.swift
//  Shinkansleep — Intelligence
//
//  Ask Shinkansleep (docs/AI.md 5): a cascade router.
//  1. Core's `AskKeywordParser` (rules, en + ja). Confident intents go straight to the
//     deterministic `AskExecutor`: fast, offline, testable.
//  2. Open questions → `AskModelRouter` (guided generation, evidence-checked, 2 s).
//  3. Still open → `AskAgent` (tools + budget + grounding check, 6 s).
//  Anything that fails → the deterministic help answer. Mutations come back as a validated
//  `ProposedAction` and are applied only by `confirm(_:)` (the user's tap), with undo.
//

import Foundation
import Observation

@MainActor
@Observable
final class AskService {
    @ObservationIgnored private let services: AppServices
    @ObservationIgnored private let store: IntelligenceStore
    @ObservationIgnored private let calendarReader = CalendarEventReader()

    private(set) var isAnswering = false

    init(services: AppServices, store: IntelligenceStore) {
        self.services = services
        self.store = store
    }

    static func suggestions(japanese: Bool) -> [String] {
        japanese
            ? ["9時の会議に間に合う？", "なぜアラームが変わった？", "新幹線は遅れてる？", "明日のアラームをスキップ"]
            : ["Can I make my 9:00 meeting?", "Why did my alarm move?", "Is my train late?", "Skip tomorrow's alarm"]
    }

    func snapshot(locale: Locale, now: Date = Date()) async -> AskSnapshot {
        let calendar = services.refresh.calendar
        var snap = AskSnapshot(now: now, calendar: calendar, locale: locale, plans: services.planStore.plans,
                               decisions: services.refresh.decisions, statuses: services.statusCache.statuses,
                               prediction: nil, firstEvent: nil, extras: store.extras, overrides: store.overrides)
        if let primary = snap.primary {
            let departure = WakePlanner.departureDate(for: primary.plan, wakeDate: primary.occurrence, calendar: calendar)
            snap.prediction = await ForecastClient(baseURL: services.settings.backendURL)
                .prediction(line: primary.plan.line, departure: departure, japanese: snap.japanese)
            if store.calendarEnabled {
                snap.firstEvent = calendarReader.firstEvent(onDayOf: primary.occurrence, notBefore: primary.occurrence,
                                                            calendar: calendar)
            }
        }
        return snap
    }

    func ask(_ utterance: String, locale: Locale = .current) async -> AskOutcome {
        let trimmed = utterance.trimmingCharacters(in: .whitespacesAndNewlines)
        let japanese = GroundingText.containsJapanese(trimmed) || locale.identifier.hasPrefix("ja")
        let answerLocale = Locale(identifier: japanese ? "ja_JP" : "en_US")
        guard !trimmed.isEmpty else {
            return AskOutcome(text: AskAnswerTemplate.help(ja: japanese), intent: .unsupported, source: .fallback)
        }
        isAnswering = true
        defer { isAnswering = false }
        let start = ContinuousClock.now
        let snap = await snapshot(locale: answerLocale)

        // Stage 1: rules.
        let parsed = AskKeywordParser.parse(trimmed, locale: answerLocale, now: snap.now, calendar: snap.calendar)
        guard case .openQuestion = parsed else {
            let outcome = AskExecutor.execute(parsed, snapshot: snap)
            log(.askRouter, outcome: outcome, start: start, usedModel: false)
            return outcome
        }

        let modelReady = store.smartFeaturesEnabled && IntelligenceAvailability.shared.isAvailable(for: answerLocale)
        guard modelReady else {
            var outcome = AskExecutor.execute(parsed, snapshot: snap)
            outcome.failure = "unavailable"
            log(.askRouter, outcome: outcome, start: start, usedModel: false)
            return outcome
        }

        // Stage 2: guided classification, evidence-checked.
        let routed = await AskModelRouter.classify(trimmed, snapshot: snap)
        if let intent = routed.intent, intent != .unsupported, !Self.isOpen(intent) {
            var outcome = AskExecutor.execute(intent, snapshot: snap)
            outcome.source = .modelRouter
            log(.askRouter, outcome: outcome, start: start, usedModel: true)
            return outcome
        }
        if routed.intent == .unsupported {
            let outcome = AskExecutor.execute(.unsupported, snapshot: snap)
            log(.askRouter, outcome: outcome, start: start, usedModel: true)
            return outcome
        }

        // Stage 3: tool-calling agent with a grounding check on its final text.
        do {
            let result = try await AskAgent.run(trimmed, snapshot: snap)
            guard result.grounding.ok else {
                var outcome = AskExecutor.execute(parsed, snapshot: snap)
                outcome.failure = "ungrounded"
                log(.askAgent, outcome: outcome, start: start, usedModel: true, toolTrace: result.toolCalls)
                return outcome
            }
            var text = result.text
            if result.proposal != nil {
                text += japanese ? "（確認するまで何も変わりません。）" : " Nothing changes until you confirm."
            }
            let outcome = AskOutcome(text: text, intent: parsed, proposal: result.proposal, source: .agent)
            log(.askAgent, outcome: outcome, start: start, usedModel: true, toolTrace: result.toolCalls)
            return outcome
        } catch {
            var outcome = AskExecutor.execute(parsed, snapshot: snap)
            outcome.failure = IntelligenceRuntime.code(for: error)
            log(.askAgent, outcome: outcome, start: start, usedModel: true)
            return outcome
        }
    }

    /// The user tapped Confirm. Re-validated against the current plans, then the alarms are
    /// rescheduled. Returns false when the proposal is no longer valid.
    func confirm(_ proposal: ProposedAction) async -> Bool {
        let ok = store.apply(proposal, plans: services.planStore.plans, now: Date(), calendar: services.refresh.calendar)
        if ok { await services.refresh.refresh(trigger: .planChanged, fetch: false) }
        return ok
    }

    func undo() async {
        store.undo()
        await services.refresh.refresh(trigger: .planChanged, fetch: false)
    }

    var canUndo: Bool { store.canUndo }

    func setTravelMinutes(_ minutes: Int) async {
        let snap = await snapshot(locale: .current)
        guard let plan = snap.primary?.plan else { return }
        store.setTravelMinutes(minutes, for: plan.id)
    }

    private static func isOpen(_ intent: AskIntent) -> Bool {
        if case .openQuestion = intent { return true }
        return false
    }

    private func log(_ feature: IntelligenceEvalRecord.Feature, outcome: AskOutcome, start: ContinuousClock.Instant,
                     usedModel: Bool, toolTrace: [String] = []) {
        store.log(IntelligenceEvalRecord(at: Date(), feature: feature,
                                         promptVersion: feature == .askAgent ? AskAgent.promptVersion : AskModelRouter.promptVersion,
                                         modelVariant: usedModel ? IntelligenceAvailability.modelVariantDescription : "rules",
                                         latencyMilliseconds: IntelligenceRuntime.milliseconds(since: start),
                                         usedModel: usedModel && outcome.failure == nil,
                                         verdict: outcome.failure ?? "ok:\(outcome.intent.kindName)",
                                         toolTrace: toolTrace))
    }
}
