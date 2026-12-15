//
//  IntelligenceAskExecutorTests.swift
//  ShinkansleepTests
//
//  Deterministic Ask execution (docs/AI.md 5.1): the plan/day resolution, feasibility answers,
//  and the guarantee that every proposal the executor returns already validates and is never
//  later than the latest safe wake. Runs all 120 golden utterances end to end (parse → execute).
//

import Foundation
import Testing
@testable import Shinkansleep

@Suite("Intelligence ask executor")
struct IntelligenceAskExecutorTests {

    private func snapshot(plans: [TrainPlan] = [Golden.plan()], status: LineStatus? = Golden.status(.normal),
                          extras: [UUID: PlanExtras] = [:], locale: Locale = Golden.en,
                          event: AskEvent? = nil, now: Date = Golden.now) -> AskSnapshot {
        var statuses: [ShinkansenLine: LineStatus] = [:]
        if let status { statuses[status.line] = status }
        return AskSnapshot(now: now, calendar: Golden.tokyo, locale: locale, plans: plans, decisions: [:],
                           statuses: statuses, prediction: nil, firstEvent: event, extras: extras,
                           overrides: PlanOverrides())
    }

    @Test func skipProposesTheNextOccurrence() {
        let outcome = AskExecutor.execute(.skipNext(day: .nextAlarm), snapshot: snapshot())
        #expect(outcome.proposal == .skip(planID: Golden.plan().id, date: Golden.at(6, 0)))
        #expect(outcome.text.contains("Nothing changes until you confirm"))
    }

    @Test func setWakeTomorrowIsValidated() {
        let ok = AskExecutor.execute(.setWake(day: .tomorrow, hour: 6, minute: 10), snapshot: snapshot())
        #expect(ok.proposal == .setOneOffWake(planID: Golden.plan().id, date: Golden.at(6, 0, day: 15), hour: 6, minute: 10))

        // Departure 7:05 − prep 45 = 6:20 is the latest safe wake.
        let late = AskExecutor.execute(.setWake(day: .tomorrow, hour: 6, minute: 30), snapshot: snapshot())
        #expect(late.proposal == nil)
        #expect(late.text.contains("6:20"))
    }

    @Test func canIMakeItAsksForTravelTimeFirst() {
        let outcome = AskExecutor.execute(.canIMakeIt(eventTime: DateComponents(hour: 9, minute: 0)), snapshot: snapshot())
        #expect(outcome.needsTravelMinutes)
        #expect(outcome.proposal == nil)
    }

    @Test func canIMakeItUsesTravelTimeAndCalendar() {
        let plan = Golden.plan()
        let extras = [plan.id: PlanExtras(travelToEventMinutes: 90)]
        // 7:05 + 90 = 8:35 → 25 min before a 9:00 event.
        let spoken = AskExecutor.execute(.canIMakeIt(eventTime: DateComponents(hour: 9, minute: 0)),
                                         snapshot: snapshot(extras: extras))
        #expect(spoken.text.hasPrefix("Yes"))
        #expect(spoken.text.contains("25"))

        // No time in the question: the first calendar event of the wake day is used.
        let event = AskEvent(title: "Standup", start: Golden.at(8, 40))
        let fromCalendar = AskExecutor.execute(.canIMakeIt(eventTime: nil), snapshot: snapshot(extras: extras, event: event))
        #expect(fromCalendar.text.hasPrefix("It's tight"))

        let suspended = AskExecutor.execute(.canIMakeIt(eventTime: DateComponents(hour: 9, minute: 0)),
                                            snapshot: snapshot(status: Golden.status(.suspended), extras: extras))
        #expect(suspended.text.contains("suspended"))
    }

    @Test func noPlanAnswers() {
        let outcome = AskExecutor.execute(.skipNext(day: .nextAlarm), snapshot: snapshot(plans: []))
        #expect(outcome.proposal == nil)
        #expect(outcome.text == AskAnswerTemplate.noPlan(ja: false))
    }

    @Test func japaneseAnswers() {
        let outcome = AskExecutor.execute(.whyAlarmMoved, snapshot: snapshot(locale: Golden.ja))
        #expect(GroundingText.containsJapanese(outcome.text))
        #expect(outcome.text.contains("6時"))
    }

    /// Every golden utterance end to end: mutations carry a valid proposal (or an explanation),
    /// non-mutations never carry one, and no proposal is later than the safe wake.
    @Test func goldenUtterancesProduceOnlySafeProposals() {
        let plan = Golden.plan()
        var problems: [String] = []
        for locale in [Golden.en, Golden.ja] {
            let snap = snapshot(locale: locale)
            for item in GoldenAsk.cases {
                let intent = AskKeywordParser.parse(item.utterance, locale: locale, now: Golden.now, calendar: Golden.tokyo)
                let outcome = AskExecutor.execute(intent, snapshot: snap)
                if outcome.text.isEmpty { problems.append("empty: \(item.utterance)") }
                guard let proposal = outcome.proposal else { continue }
                if !intent.isMutation { problems.append("proposal for non-mutation: \(item.utterance)") }
                let validation = proposal.validate(plans: [plan], now: Golden.now, calendar: Golden.tokyo)
                if case .failure(let error) = validation { problems.append("invalid \(error): \(item.utterance)") }
                if case .setOneOffWake(_, let date, let hour, let minute) = proposal {
                    let day = Golden.tokyo.startOfDay(for: date)
                    let wake = ProposedAction.wakeDate(hour: hour, minute: minute, plan: plan, day: day, calendar: Golden.tokyo)
                    let safe = ProposedAction.latestSafeWake(plan: plan, day: day, calendar: Golden.tokyo)
                    if let wake, wake > safe { problems.append("later than safe: \(item.utterance)") }
                }
            }
        }
        #expect(problems.isEmpty, "\(problems)")
    }
}

@Suite("Intelligence forecast wire")
struct IntelligenceForecastWireTests {
    private let json = """
    {"line":"tokaido","departureAt":"2026-12-15T07:05:00+09:00","generatedAt":"2026-12-14T21:00:00Z",
     "horizonMinutes":600,"source":"model","modelVersion":"ordinal-test","trainedThrough":null,
     "thresholds":[{"minutes":10,"p":0.4,"interval":[0.35,0.45],"observable":true},
                   {"minutes":15,"p":0.3,"interval":[0.2,0.4],"observable":true},
                   {"minutes":30,"p":0.1,"interval":[0.05,0.2],"observable":false}],
     "drivers":[{"feature":"heavySnow@Maibara","direction":"up","text":"Heavy snow is forecast near Maibara.","textJa":"米原付近で大雪の予報です。"}]}
    """

    @Test func decodesAndPrefersFifteenMinutes() throws {
        let wire = try JSONDecoder().decode(DelayForecastWire.self, from: Data(json.utf8))
        let prediction = try #require(wire.prediction(japanese: false))
        #expect(prediction.thresholdMinutes == 15)
        #expect(abs(prediction.probability - 0.3) < 1e-9)
        #expect(abs(prediction.confidence - 0.8) < 1e-9)
        #expect(prediction.rationale == "Heavy snow is forecast near Maibara.")
        #expect(wire.prediction(japanese: true)?.rationale == "米原付近で大雪の予報です。")
    }

    @Test func priorHalvesConfidence() throws {
        var wire = try JSONDecoder().decode(DelayForecastWire.self, from: Data(json.utf8))
        wire.source = "prior"
        let prediction = try #require(wire.prediction(japanese: false))
        #expect(abs(prediction.confidence - 0.4) < 1e-9)
    }
}
