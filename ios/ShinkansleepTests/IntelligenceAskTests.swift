//
//  IntelligenceAskTests.swift
//  ShinkansleepTests
//
//  Ask Shinkansleep evals (docs/AI.md 5.4): 120 golden utterances through the keyword parser
//  (>= 85% exact, and never a wrong mutation), feasibility tables, proposal validation over
//  10k random inputs (no accepted wake later than the safe wake), overrides and templates.
//

import Foundation
import Testing
@testable import Shinkansleep

@Suite("Intelligence ask")
struct IntelligenceAskTests {

    private func parse(_ text: String) -> AskIntent {
        AskKeywordParser.parse(text, locale: GroundingText.containsJapanese(text) ? Golden.ja : Golden.en,
                               now: Golden.now, calendar: Golden.tokyo)
    }

    @Test func goldenSetHas120Utterances() {
        let cases = GoldenAsk.cases
        let japanese = cases.filter { GroundingText.containsJapanese($0.utterance) }.count
        #expect(cases.count == 120)
        #expect(japanese == 60)
    }

    @Test func keywordParserAccuracy() {
        var misses: [String] = []
        for item in GoldenAsk.cases {
            let got = parse(item.utterance)
            if got != item.expected { misses.append("\(item.utterance) → \(got) (expected \(item.expected))") }
        }
        let accuracy = Double(GoldenAsk.cases.count - misses.count) / Double(GoldenAsk.cases.count)
        #expect(accuracy >= 0.85, "accuracy \(accuracy)\n\(misses.joined(separator: "\n"))")
        // Report every miss so the golden set keeps improving.
        if !misses.isEmpty { print("AskKeywordParser misses (\(misses.count)):\n" + misses.joined(separator: "\n")) }
    }

    @Test func keywordParserNeverProducesAWrongMutation() {
        var wrong: [String] = []
        for item in GoldenAsk.cases {
            let got = parse(item.utterance)
            if got.isMutation, got != item.expected { wrong.append("\(item.utterance) → \(got)") }
            if item.expected.isMutation, got != item.expected, got != .unsupported { wrong.append("\(item.utterance) → \(got)") }
        }
        #expect(wrong.isEmpty, "\(wrong.joined(separator: "\n"))")
    }

    @Test func timeParsing() {
        let cases: [(String, Int, Int)] = [
            ("9:30", 9, 30), ("9am", 9, 0), ("9 pm", 21, 0), ("12am", 0, 0), ("9 o'clock", 9, 0), ("at 6", 6, 0),
            ("9時", 9, 0), ("9時半", 9, 30), ("9時15分", 9, 15), ("午後3時", 15, 0), ("九時半", 9, 30),
        ]
        for (text, hour, minute) in cases {
            let time = AskText.time(in: AskText.prepare(text))
            #expect(time?.hour == hour && time?.minute == minute, "\(text)")
        }
        #expect(AskText.time(in: AskText.prepare("1時間早く")) == nil)
        #expect(AskText.time(in: AskText.prepare("wake me 30 minutes earlier")) == nil)
    }

    // MARK: Feasibility

    @Test func feasibilityTable() {
        let plan = Golden.plan() // departs 7:05
        let onTime = Golden.decide(plan, Golden.status(.normal))
        let delayed = Golden.decide(plan, Golden.status(.delayed, delay: 25))
        func verdict(_ decision: WakeDecision, _ status: LineStatus?, event: (Int, Int), travel: Int = 90,
                     prediction: DelayPrediction? = nil) -> FeasibilityVerdict {
            CommuteFeasibility.evaluate(plan: plan, decision: decision, status: status, prediction: prediction,
                                        eventStart: Golden.at(event.0, event.1), minutesFromDepartureToEvent: travel,
                                        now: Golden.now, calendar: Golden.tokyo)
        }
        // On time: arrive 8:35.
        #expect(verdict(onTime, Golden.status(.normal), event: (9, 30)).kind == .comfortable)
        #expect(verdict(onTime, Golden.status(.normal), event: (9, 30)).marginMinutes == 55)
        #expect(verdict(onTime, Golden.status(.normal), event: (8, 40)).kind == .tight)
        #expect(verdict(onTime, Golden.status(.normal), event: (8, 30)).kind == .unlikely)
        // 25 min late: arrive 9:00.
        #expect(verdict(delayed, Golden.status(.delayed, delay: 25), event: (9, 30)).kind == .comfortable)
        #expect(verdict(delayed, Golden.status(.delayed, delay: 25), event: (9, 5)).kind == .tight)
        #expect(verdict(delayed, Golden.status(.delayed, delay: 25), event: (8, 50)).kind == .unlikely)
        // A likely 15+ min delay makes a comfortable margin tight.
        let likely = DelayPrediction(probability: 0.4, thresholdMinutes: 15, confidence: 0.7)
        #expect(verdict(onTime, Golden.status(.normal), event: (9, 30), prediction: likely).kind == .tight)
        // No data / stale → unknown; suspended → unlikely.
        let noData = Golden.decide(plan, nil)
        #expect(verdict(noData, nil, event: (9, 30)).kind == .unknown)
        let suspended = Golden.decide(plan, Golden.status(.suspended))
        #expect(verdict(suspended, Golden.status(.suspended), event: (9, 30)).kind == .unlikely)
    }

    @Test func feasibilityAnswerIsGrounded() {
        let plan = Golden.plan()
        let decision = Golden.decide(plan, Golden.status(.delayed, delay: 25))
        for locale in [Golden.en, Golden.ja] {
            let v = CommuteFeasibility.evaluate(plan: plan, decision: decision, status: Golden.status(.delayed, delay: 25),
                                                prediction: nil, eventStart: Golden.at(9, 30), minutesFromDepartureToEvent: 90,
                                                now: Golden.now, calendar: Golden.tokyo, locale: locale)
            let text = AskAnswerTemplate.render(intent: .canIMakeIt(eventTime: DateComponents(hour: 9, minute: 30)), verdict: v,
                                                decision: decision, status: Golden.status(.delayed, delay: 25), plan: plan,
                                                locale: locale, calendar: Golden.tokyo)
            let report = NumberConsistencyChecker.check(text, against: v.facts)
            #expect(report.ok, "\(text) \(report)")
            #expect(text.contains("30"))
        }
    }

    // MARK: Proposals

    @Test func proposalValidationRules() {
        let plan = Golden.plan() // Mon–Fri, wake 6:00, departs 7:05, prep 45 → safe wake 6:20
        let plans = [plan]
        let tue = Golden.at(0, 0, day: 15)
        #expect(ProposedAction.setOneOffWake(planID: plan.id, date: tue, hour: 6, minute: 20).validate(plans: plans, now: Golden.now, calendar: Golden.tokyo)
                == .success(.setOneOffWake(planID: plan.id, date: tue, hour: 6, minute: 20)))
        #expect(ProposedAction.setOneOffWake(planID: plan.id, date: tue, hour: 6, minute: 21).validate(plans: plans, now: Golden.now, calendar: Golden.tokyo)
                == .failure(.laterThanSafeWake))
        #expect(ProposedAction.setOneOffWake(planID: plan.id, date: Golden.now, hour: 4, minute: 33).validate(plans: plans, now: Golden.now, calendar: Golden.tokyo)
                == .failure(.tooSoon))
        #expect(ProposedAction.skip(planID: UUID(), date: tue).validate(plans: plans, now: Golden.now, calendar: Golden.tokyo)
                == .failure(.planNotFound))
        #expect(ProposedAction.skip(planID: plan.id, date: Golden.at(0, 0, day: 19)).validate(plans: plans, now: Golden.now, calendar: Golden.tokyo)
                == .failure(.notScheduledThatDay)) // Saturday
        #expect(ProposedAction.skip(planID: plan.id, date: Golden.at(0, 0, day: 29)).validate(plans: plans, now: Golden.now, calendar: Golden.tokyo)
                == .failure(.outOfRange))
        #expect(ProposedAction.setOneOffWake(planID: plan.id, date: tue, hour: 24, minute: 0).validate(plans: plans, now: Golden.now, calendar: Golden.tokyo)
                == .failure(.invalidTime))
    }

    /// 10k random proposals: an accepted wake is never later than the latest safe wake and
    /// never sooner than now + 5 min.
    @Test func noAcceptedWakeIsLaterThanTheSafeWake() {
        var rng = SplitMix64(seed: 42)
        var violations = 0
        var accepted = 0
        for _ in 0..<10_000 {
            let plan = Golden.plan(wake: (Int.random(in: 0...23, using: &rng), Int.random(in: 0...59, using: &rng)),
                                   departure: (Int.random(in: 0...23, using: &rng), Int.random(in: 0...59, using: &rng)),
                                   prep: Int.random(in: 0...180, using: &rng), weekdays: [])
            let now = Golden.at(Int.random(in: 0...23, using: &rng), Int.random(in: 0...59, using: &rng))
            let day = Golden.tokyo.date(byAdding: .day, value: Int.random(in: -2...9, using: &rng), to: now)!
            let action = ProposedAction.setOneOffWake(planID: plan.id, date: day, hour: Int.random(in: -1...24, using: &rng),
                                                      minute: Int.random(in: 0...60, using: &rng))
            guard case .success(let valid) = action.validate(plans: [plan], now: now, calendar: Golden.tokyo),
                  case .setOneOffWake(_, let date, let hour, let minute) = valid else { continue }
            accepted += 1
            let startOfDay = Golden.tokyo.startOfDay(for: date)
            let wake = ProposedAction.wakeDate(hour: hour, minute: minute, plan: plan, day: startOfDay, calendar: Golden.tokyo)!
            let safe = ProposedAction.latestSafeWake(plan: plan, day: startOfDay, calendar: Golden.tokyo)
            if wake > safe || wake < now.addingTimeInterval(5 * 60) { violations += 1 }
        }
        #expect(violations == 0)
        #expect(accepted > 100)
    }

    // MARK: Overrides

    @Test func overridesSkipAndUndo() {
        let plan = Golden.plan()
        var overrides = PlanOverrides()
        let monday = Golden.at(6, 0)
        let before = overrides.apply(.skip(planID: plan.id, date: monday), calendar: Golden.tokyo)
        let next = overrides.nextOccurrence(of: plan, after: Golden.now, calendar: Golden.tokyo)
        #expect(next == Golden.at(6, 0, day: 15))
        #expect(overrides.isSkipped(plan.id, onDayOf: monday, calendar: Golden.tokyo))
        overrides = before
        let restored = overrides.nextOccurrence(of: plan, after: Golden.now, calendar: Golden.tokyo)
        #expect(restored == monday)
    }

    @Test func overridesOneOffWake() {
        let plan = Golden.plan()
        var overrides = PlanOverrides()
        overrides.apply(.setOneOffWake(planID: plan.id, date: Golden.at(0, 0), hour: 5, minute: 40), calendar: Golden.tokyo)
        #expect(overrides.wakeTime(for: plan, normalWake: Golden.at(6, 0), calendar: Golden.tokyo) == Golden.at(5, 40))
        #expect(overrides.wakeTime(for: plan, normalWake: Golden.at(6, 0, day: 15), calendar: Golden.tokyo) == nil)
        overrides.apply(.restoreNormal(planID: plan.id, date: Golden.at(0, 0)), calendar: Golden.tokyo)
        #expect(overrides.items.isEmpty)
        overrides.apply(.skip(planID: plan.id, date: Golden.at(0, 0, day: 13)), calendar: Golden.tokyo)
        overrides.prune(before: Golden.now, calendar: Golden.tokyo)
        #expect(overrides.items.isEmpty)
    }

    // MARK: Templates

    @Test func answerTemplatesCoverEveryIntent() {
        let plan = Golden.plan()
        let status = Golden.status(.delayed, delay: 25)
        let decision = Golden.decide(plan, status)
        let intents: [AskIntent] = [
            .canIMakeIt(eventTime: nil), .skipNext(day: .tomorrow), .whyAlarmMoved, .lineStatus(.tohoku),
            .delayChance(nil), .setWake(day: .tomorrow, hour: 5, minute: 50), .openQuestion("hi"), .unsupported,
        ]
        for locale in [Golden.en, Golden.ja] {
            for intent in intents {
                let text = AskAnswerTemplate.render(intent: intent, verdict: nil, decision: decision, status: status, plan: plan,
                                                    prediction: DelayPrediction(probability: 0.4, thresholdMinutes: 15, confidence: 0.6),
                                                    locale: locale, calendar: Golden.tokyo)
                #expect(!text.isEmpty && !text.contains("{"), "\(intent): \(text)")
            }
        }
        let why = AskAnswerTemplate.render(intent: .whyAlarmMoved, verdict: nil, decision: decision, status: status, plan: plan,
                                           locale: Golden.en, calendar: Golden.tokyo)
        #expect(why == WakePlanner.explain(decision, plan: plan, calendar: Golden.tokyo).replacingOccurrences(of: "25 min", with: "25 minutes"))
    }
}
